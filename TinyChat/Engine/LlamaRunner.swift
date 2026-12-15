import Foundation
import llama

enum LlamaError: LocalizedError {
    case modelLoadFailed(String)
    case contextFailed
    case notLoaded
    case decodeFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .modelLoadFailed(let name): return "Couldn't open \(name). The file might be incomplete or not a GGUF model."
        case .contextFailed: return "Couldn't set up the model's memory. Try closing other apps."
        case .notLoaded: return "No model is loaded yet."
        case .decodeFailed(let code): return "The model stumbled while thinking (code \(code))."
        }
    }
}

/// Thin, thread-confined wrapper around llama.cpp.
/// Every llama call happens on one serial queue, so the C state is never touched concurrently.
final class LlamaRunner: @unchecked Sendable {
    static let shared = LlamaRunner()

    private let queue = DispatchQueue(label: "tinychat.llama", qos: .userInitiated)
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private(set) var loadedPath: String?
    private var nCtx: Int32 = 1024
    private var nBatch: Int32 = 512
    /// Tokens currently sitting in the KV cache (sequence 0), so the next turn can reuse the shared prefix.
    private var cached: [llama_token] = []
    private var bannedTokens: [llama_token] = []
    private var startToken: llama_token?

    // Each generate() call gets a number; cancelling marks everything up to a number as stopped.
    // (A plain bool could be reset by a new request before the old loop noticed it.)
    private let cancelLock = NSLock()
    private var genCounter = 0
    private var cancelledUpTo = 0

    private init() {
        queue.sync { llama_backend_init() }
    }

    // MARK: Loading

    func load(path: String) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.loadSync(path: path)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func loadSync(path: String) throws {
        if loadedPath == path, ctx != nil { return }
        unloadSync()

        var mparams = llama_model_default_params()
        #if targetEnvironment(simulator)
        mparams.n_gpu_layers = 0
        #else
        mparams.n_gpu_layers = 99
        #endif
        guard let m = llama_model_load_from_file(path, mparams) else {
            throw LlamaError.modelLoadFailed((path as NSString).lastPathComponent)
        }

        let trainCtx = llama_model_n_ctx_train(m)
        let ctxSize = UInt32(max(256, min(trainCtx > 0 ? trainCtx : 1024, 4096)))
        let threads = Int32(max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))

        var cparams = llama_context_default_params()
        cparams.n_ctx = ctxSize
        cparams.n_batch = min(ctxSize, 512)
        cparams.n_ubatch = min(ctxSize, 512)
        cparams.n_threads = threads
        cparams.n_threads_batch = threads

        guard let c = llama_init_from_model(m, cparams) else {
            llama_model_free(m)
            throw LlamaError.contextFailed
        }

        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
        nCtx = Int32(llama_n_ctx(c))
        nBatch = Int32(cparams.n_batch)
        loadedPath = path
        cached = []

        // TinyChat was trained with <|endoftext|> at the start of each row, and should never
        // emit its tool/thinking tokens in plain chat (same bans the training probes use).
        startToken = singleSpecialToken("<|endoftext|>")
        if startToken == nil, llama_vocab_get_add_bos(vocab) {
            let bos = llama_vocab_bos(vocab)
            if bos != -1 { startToken = bos }
        }
        bannedTokens = ["<|think|>", "<|tool_call|>", "<|tool|>", "<|system|>"].compactMap(singleSpecialToken)
    }

    func unload() {
        queue.async { self.unloadSync() }
    }

    private func unloadSync() {
        if let c = ctx { llama_free(c) }
        if let m = model { llama_model_free(m) }
        ctx = nil; model = nil; vocab = nil; loadedPath = nil; cached = []
    }

    // MARK: Generation

    /// Stops every generation started so far.
    func cancel() {
        cancelLock.lock(); cancelledUpTo = genCounter; cancelLock.unlock()
    }

    private func cancel(_ gen: Int) {
        cancelLock.lock(); cancelledUpTo = max(cancelledUpTo, gen); cancelLock.unlock()
    }

    private func isCancelled(_ gen: Int) -> Bool {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return cancelledUpTo >= gen
    }

    /// Streams the assistant's reply, piece by piece.
    func generate(turns: [ChatTurn], settings: GenerationSettings) -> AsyncThrowingStream<String, Error> {
        cancelLock.lock(); genCounter += 1; let gen = genCounter; cancelLock.unlock()
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] reason in
                if case .cancelled = reason { self?.cancel(gen) }
            }
            queue.async {
                do {
                    try self.generateSync(gen: gen, turns: turns, settings: settings) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func generateSync(gen: Int, turns: [ChatTurn], settings: GenerationSettings, emit: (String) -> Void) throws {
        guard let ctx, let vocab else { throw LlamaError.notLoaded }

        let maxNew = Int32(max(16, min(settings.maxReplyTokens, Int(nCtx) / 2)))
        let tokens = promptTokens(turns: turns, budget: Int(nCtx - maxNew))

        // Reuse whatever prefix is already in the KV cache.
        var keep = 0
        while keep < min(cached.count, tokens.count), cached[keep] == tokens[keep] { keep += 1 }
        if keep == tokens.count { keep -= 1 } // always decode at least one token to get fresh logits
        let mem = llama_get_memory(ctx)
        if !llama_memory_seq_rm(mem, 0, Int32(keep), -1) {
            llama_memory_clear(mem, true)
            keep = 0
        }
        cached = Array(cached.prefix(keep))

        var pending = Array(tokens[keep...])
        while !pending.isEmpty {
            if isCancelled(gen) { return }
            let chunk = Array(pending.prefix(Int(nBatch)))
            try decode(chunk)
            cached += chunk
            pending.removeFirst(chunk.count)
        }

        let sampler = makeSampler(settings)
        defer { llama_sampler_free(sampler) }

        var utf8 = UTF8Accumulator()
        var stopper = StopFilter(stops: TinyChatFormat.stopStrings)

        var produced: Int32 = 0
        while produced < maxNew {
            if isCancelled(gen) { break }
            let token = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, token) { break }

            let text = utf8.append(piece(for: token))
            if !text.isEmpty {
                let (out, stopped) = stopper.feed(text)
                if !out.isEmpty { emit(out) }
                if stopped { return }
            }

            produced += 1
            if cached.count >= Int(nCtx) - 1 { break }
            try decode([token])
            cached.append(token)
        }
        let tail = stopper.flush()
        if !tail.isEmpty { emit(tail) }
    }

    private func decode(_ toks: [llama_token]) throws {
        var toks = toks
        let rc = toks.withUnsafeMutableBufferPointer { buf -> Int32 in
            let batch = llama_batch_get_one(buf.baseAddress, Int32(buf.count))
            return llama_decode(ctx, batch)
        }
        if rc != 0 { throw LlamaError.decodeFailed(rc) }
    }

    private func makeSampler(_ s: GenerationSettings) -> UnsafeMutablePointer<llama_sampler> {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        let nVocab = llama_vocab_n_tokens(vocab)
        if !bannedTokens.isEmpty {
            let biases = bannedTokens.map { llama_logit_bias(token: $0, bias: -.infinity) }
            biases.withUnsafeBufferPointer { buf in
                llama_sampler_chain_add(chain, llama_sampler_init_logit_bias(nVocab, Int32(buf.count), buf.baseAddress))
            }
        }
        if s.repeatPenalty > 1.0 {
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(nVocab, 64, Float(s.repeatPenalty), 0, 0))
        }
        if s.temperature <= 0.01 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(Int32(s.topK)))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(Float(s.topP), 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(Float(s.temperature)))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max - 1)))
        }
        return chain
    }

    // MARK: Tokens

    private func tokenize(_ text: String) -> [llama_token] {
        let utf8Count = text.utf8.count
        var out = [llama_token](repeating: 0, count: utf8Count + 8)
        var n = llama_tokenize(vocab, text, Int32(utf8Count), &out, Int32(out.count), false, true)
        if n < 0 {
            out = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, text, Int32(utf8Count), &out, Int32(out.count), false, true)
        }
        return Array(out.prefix(Int(max(0, n))))
    }

    private func singleSpecialToken(_ text: String) -> llama_token? {
        let t = tokenize(text)
        return t.count == 1 ? t[0] : nil
    }

    private func piece(for token: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, true)
        if n < 0 {
            buf = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, true)
        }
        return buf.prefix(Int(max(0, n))).map { UInt8(bitPattern: $0) }
    }

    /// Builds the prompt and drops the oldest turns until it fits the context window.
    private func promptTokens(turns: [ChatTurn], budget: Int) -> [llama_token] {
        let system = turns.filter { $0.role == .system }
        var convo = turns.filter { $0.role != .system }
        let prefix = startToken.map { [$0] } ?? []
        while true {
            let toks = prefix + tokenize(TinyChatFormat.prompt(system: system, turns: convo))
            if toks.count <= budget || convo.count <= 1 {
                if toks.count <= budget { return toks }
                // A single giant message: keep its tail.
                return prefix + Array(toks.suffix(budget - prefix.count))
            }
            convo.removeFirst()
            // Never start the window on an assistant turn.
            while convo.first?.role == .assistant, convo.count > 1 { convo.removeFirst() }
        }
    }
}

/// TinyChat's chat format: <|system|>…<|end|><|user|>…<|end|><|assistant|>
enum TinyChatFormat {
    static let stopStrings = ["<|end|>", "<|user|>", "<|system|>", "<|assistant|>", "<|endoftext|>"]

    static func prompt(system: [ChatTurn], turns: [ChatTurn]) -> String {
        var s = ""
        let sys = system.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !sys.isEmpty { s += "<|system|>\(sys)<|end|>" }
        for t in turns {
            s += "<|\(t.role.rawValue)|>\(t.text.trimmingCharacters(in: .whitespacesAndNewlines))<|end|>"
        }
        s += "<|assistant|>"
        return s
    }
}

/// Collects raw bytes and only releases complete UTF-8 characters (emoji can span several tokens).
struct UTF8Accumulator {
    private var bytes: [UInt8] = []

    mutating func append(_ new: [UInt8]) -> String {
        bytes += new
        // Find the longest prefix that is valid UTF-8.
        var end = bytes.count
        while end > 0 {
            if let s = String(bytes: bytes[0..<end], encoding: .utf8) {
                bytes.removeFirst(end)
                return s
            }
            end -= 1
            if bytes.count - end > 4 { break }
        }
        if bytes.count > 8 { // garbage, don't stall forever
            let s = String(decoding: bytes, as: UTF8.self)
            bytes.removeAll()
            return s
        }
        return ""
    }
}

/// Holds back text that might be the start of a stop string, and cuts the stream at a stop string.
struct StopFilter {
    let stops: [String]
    private var held = ""

    init(stops: [String]) { self.stops = stops }

    mutating func feed(_ text: String) -> (String, Bool) {
        held += text
        for stop in stops {
            if let r = held.range(of: stop) {
                let out = String(held[..<r.lowerBound])
                held = ""
                return (out, true)
            }
        }
        // Keep the longest suffix that is a prefix of some stop string.
        var keep = 0
        for stop in stops {
            let maxLen = min(stop.count - 1, held.count)
            if maxLen <= keep { continue }
            for len in stride(from: maxLen, to: keep, by: -1) where held.hasSuffix(String(stop.prefix(len))) {
                keep = len
                break
            }
        }
        let out = String(held.dropLast(keep))
        held = String(held.suffix(keep))
        return (out, false)
    }

    mutating func flush() -> String {
        defer { held = "" }
        return held
    }
}
