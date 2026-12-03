import SwiftUI
import WebKit

/// Google's own sign-in page, in a private web view that keeps nothing on disk
/// and can only go to Google. Once Google sets the account cookies libgm needs,
/// they are handed to the helper (and from there into the Keychain session);
/// the web view's store is then thrown away.
struct GoogleSignInSheet: View {
    var onCookies: ([String: String]) -> Void
    var onCancel: () -> Void
    @State private var loadError: String?
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.avatarGap) {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("accounts.google.com")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if loading {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, Theme.avatarGap + 2)
            Divider()
            ZStack {
                GoogleSignInWebView(onCookies: onCookies,
                                    onError: { loadError = $0 },
                                    onLoading: { loading = $0 })
                if let loadError {
                    ContentUnavailableView("Couldn't reach Google", systemImage: "wifi.exclamationmark",
                                           description: Text(loadError))
                        .background(.background)
                }
            }
        }
        .frame(width: 480, height: 680)
    }
}

private struct GoogleSignInWebView: NSViewRepresentable {
    var onCookies: ([String: String]) -> Void
    var onError: (String) -> Void
    var onLoading: (Bool) -> Void

    // Google refuses sign-in from views that don't look like a browser; WKWebView
    // is Safari's engine, so present Safari's full user agent.
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private static let start = URL(string:
        "https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fmessages.google.com%2Fweb%2Fconversations")!

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = Self.userAgent
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.webView = webView
        webView.load(URLRequest(url: Self.start))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.stopLoading()
        let store = nsView.configuration.websiteDataStore
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: GoogleSignInWebView
        weak var webView: WKWebView?
        private var delivered = false
        private var signedInAt: Date?

        init(parent: GoogleSignInWebView) {
            self.parent = parent
        }

        /// Only Google may load in the main frame. Anything else (a help link, an
        /// ad, a phishing redirect) opens nowhere.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // Every frame, not just the page: an embedded frame from anywhere
            // else could imitate Google's sign-in inside Google's own page.
            guard let url = action.request.url else { return .cancel }
            if url.scheme == "about" || url.scheme == "blob" || url.scheme == "data" {
                return action.targetFrame?.isMainFrame == true && url.scheme != "about" ? .cancel : .allow
            }
            guard url.scheme == "https", let host = url.host() else { return .cancel }
            return Self.isGoogle(host) ? .allow : .cancel
        }

        /// Later wins when names repeat.
        static func rank(_ cookie: HTTPCookie) -> Int {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            switch domain {
            case "messages.google.com": return 2
            case "google.com": return 1
            default: return 0
            }
        }

        static func isGoogle(_ host: String) -> Bool {
            let host = host.lowercased()
            return ["google.com", "gstatic.com", "googleusercontent.com", "youtube.com"].contains { suffix in
                host == suffix || host.hasSuffix("." + suffix)
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.onLoading(true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.onLoading(false)
            checkCookies()
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            checkCookies()
            return .allow
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        private func report(_ error: Error) {
            parent.onLoading(false)
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return } // blocked by our own policy
            parent.onError(error.localizedDescription)
        }

        /// Signed in once SAPISID exists. libgm also wants messages.google.com's
        /// OSID cookie, which appears when the redirect lands there, so wait for
        /// it, but hand over what there is after 15 seconds rather than hang.
        private func checkCookies(force: Bool = false) {
            guard !delivered, let webView else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                Task { @MainActor in
                    let google = cookies.filter { Self.isGoogle($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
                    guard google.contains(where: { $0.name == "SAPISID" }) else { return }
                    if self.signedInAt == nil {
                        self.signedInAt = Date()
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(15))
                            self.checkCookies(force: true)
                        }
                    }
                    guard force || google.contains(where: { $0.name == "OSID" }) else { return }
                    self.deliver(google)
                }
            }
        }

        private func deliver(_ cookies: [HTTPCookie]) {
            guard !delivered else { return }
            delivered = true
            // A name can repeat across Google's domains. libgm sends these to
            // messages.google.com, so take what that host would get: its own
            // cookie first (OSID), then the shared .google.com account cookies,
            // and anything else only when neither has one.
            var byName: [String: String] = [:]
            for cookie in cookies.sorted(by: { Self.rank($0) < Self.rank($1) }) {
                byName[cookie.name] = cookie.value
            }
            webView?.stopLoading()
            parent.onCookies(byName)
        }
    }
}
