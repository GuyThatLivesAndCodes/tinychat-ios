import SwiftUI
import WebKit

/// A page of guythatlives.net, signed in with your token (sent as a header, never in the address).
/// Links that leave the site open in the system browser.
struct SiteWebView: UIViewRepresentable {
    let next: String
    let token: String?
    @Binding var loading: Bool

    func makeCoordinator() -> Coordinator { Coordinator(loading: $loading) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .automatic
        context.coordinator.load(web, next: next, token: token)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var loading: Binding<Bool>
        private var token: String?
        private var next = "/"
        private var reopened = false
        init(loading: Binding<Bool>) { self.loading = loading }

        func load(_ web: WKWebView, next: String, token: String?) {
            self.token = token
            self.next = next
            var comps = URLComponents(url: SiteAPI.base, resolvingAgainstBaseURL: false)!
            if let token {
                comps.path = "/app/open"
                comps.queryItems = [URLQueryItem(name: "next", value: next)]
                var req = URLRequest(url: comps.url!)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                web.load(req)
            } else {
                comps.path = next
                web.load(URLRequest(url: comps.url!))
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            let host = url.host?.lowercased() ?? ""
            if url.scheme == "about" || host == SiteAPI.base.host || host.hasSuffix("." + (SiteAPI.base.host ?? "")) {
                // The sign-in can lapse when another web view opens; if the site asks to sign in, open again once.
                if token != nil, !reopened, url.path.hasPrefix("/login") {
                    reopened = true
                    decisionHandler(.cancel)
                    load(webView, next: next, token: token)
                    return
                }
                decisionHandler(.allow)
            } else {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading.wrappedValue = true }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading.wrappedValue = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loading.wrappedValue = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loading.wrappedValue = false }
    }
}

/// Full-screen website game with a close button.
struct SiteGameScreen: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let title: String
    let page: String
    @State private var loading = true

    var body: some View {
        NavigationStack {
            SiteWebView(next: page, token: state.account.isSignedIn ? state.account.client.token : nil, loading: $loading)
                .ignoresSafeArea(edges: .bottom)
                .background(Theme.paper)
                .overlay { if loading { ProgressView().controlSize(.large) } }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onDisappear { Task { await state.carvus.sync() } }
    }
}
