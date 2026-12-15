# TinyChat for iPhone

Chat with TinyChat, the tiny from-scratch language model, right on your phone.

- **On this phone:** download a TinyChat GGUF once (V14.1 is ~114 MB) and chat fully offline. Runs on llama.cpp with Metal.
- **Online:** send chats to the TinyChat website (guythatlives.net) through its public OpenAI-compatible `/v1` API. No account or key needed. The app lists whatever models the site hosts and picks the newest TinyChat by default.

## Features

- Streaming replies with a typing indicator, stop button, "try again", copy, and edit-and-resend.
- Chat history (stays on the phone), search, rename, share, swipe to delete.
- Model library: download V14.1, import any `.gguf` from Files, add a model from a link, or drop files into **Files › On My iPhone › TinyChat › Models**.
- Settings: personality (system prompt), creativity, top-k, top-p, repeat penalty, reply length.
- Keeps long chats inside the 1,024-token window by dropping the oldest turns. Reuses the KV cache between turns so replies start fast.
- Uses TinyChat's own prompt format (`<|system|>…<|end|><|user|>…<|end|><|assistant|>`), starts with `<|endoftext|>` like training, and bans the `<|think|>` / tool tokens just like the training probes.

## Getting the .ipa (no Mac needed)

Every push to `main` runs **Actions › Build unsigned IPA** on a free macOS runner.

1. Open the repo's **Actions** tab and click the latest green run.
2. Download the **TinyChat-ipa** artifact and unzip it to get `TinyChat.ipa`.
3. Open Sideloadly, plug in the iPhone, drag `TinyChat.ipa` in, sign in with your Apple ID, and hit Start.
4. On the phone: **Settings › General › VPN & Device Management**, trust your Apple ID. Free Apple IDs need a re-sideload every 7 days.

Tag a version (`git tag v0.1.0 && git push --tags`) to also attach the `.ipa` to a GitHub release.

Requires iOS 17 or newer. Device only (the llama.cpp framework has no simulator slice).

## Project layout

```
project.yml                     XcodeGen spec (the .xcodeproj is generated, not committed)
Packages/LlamaBinary            Prebuilt llama.cpp xcframework (release b10752, pinned by checksum)
TinyChat/Engine/LlamaRunner     llama.cpp wrapper: load, prompt, sample, stream, stop strings
TinyChat/Engine/RemoteClient    RemoteChatClient protocol + placeholder HTTP client
TinyChat/Stores                 AppState (chats, settings, sending) and ModelStore (downloads, files)
TinyChat/Views                  SwiftUI screens
TinyChat/Theme                  Colors, avatar mark, button styles
```

## Building on a Mac (optional)

```
brew install xcodegen
xcodegen generate
open TinyChat.xcodeproj
```

## Online mode and the website

`TinyChatWebClient` talks to the site's `lib/openai-api.js`: `GET /v1/models` and streaming `POST /v1/chat/completions`. It sends temperature, top_p, top_k, repeat_penalty and max_tokens, which the server reads. No server changes were needed. Thinking models (V10+) answer at Low effort with no tools over this API. Model downloads from the site (`/models/...`) need a login, so on-device downloads come from Hugging Face instead. Under Models › Advanced you can point the app at another server, e.g. your PC on home Wi-Fi.

## Updating llama.cpp

Pick a release from llama.cpp's GitHub releases, then in `Packages/LlamaBinary/Package.swift` change the tag in the URL and set the checksum to the zip's SHA-256 (`shasum -a 256 llama-<tag>-xcframework.zip`).
