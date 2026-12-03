import RelayCore
import SwiftUI
import WebKit

/// The sign-in's cookie jar. It lives in memory only, never on disk, and is
/// shared by every sign-in view, so a pairing that fails after the sign-in can
/// be tried again without typing the password again. It is emptied once a
/// pairing succeeds or the sign-in is abandoned.
@MainActor
enum SignInSession {
    private(set) static var store = WKWebsiteDataStore.nonPersistent()

    /// Drops the Google sign-in: the next sign-in starts from an empty jar.
    static func reset() {
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        store = .nonPersistent()
    }
}

/// Google's sign-in as a step inside the welcome screen: a slim bar that says
/// where the page comes from, and Google's page in a card under it.
struct GoogleSignInStep: View {
    var hint: String?
    var onCookies: ([String: String], String?) -> Void
    var onBack: () -> Void
    @State private var loadError: String?
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.avatarGap) {
                Button(action: onBack) {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                Spacer()
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("accounts.google.com")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                // Balances the Back button so the address sits in the middle.
                ProgressView().controlSize(.small).opacity(loading ? 1 : 0)
                    .frame(width: 60, alignment: .trailing)
            }
            .padding(.bottom, Theme.avatarGap + 2)
            ZStack {
                GoogleSignInWebView(hint: hint, onCookies: onCookies,
                                    onError: { loadError = $0 },
                                    onLoading: { loading = $0 })
                if let loadError {
                    ContentUnavailableView {
                        Label("Couldn't reach Google", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Back", action: onBack)
                    }
                    .background(.background)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
            Text("Sign in with the Google account Google Messages uses on your phone. Passkeys only work in web browsers, so Google will offer a tap on your phone or your password instead.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, Theme.gutter)
        }
        .frame(maxWidth: 460, minHeight: 340, maxHeight: 640)
    }
}

/// Google's own sign-in page, in a private web view that keeps nothing on disk
/// and can only go to Google. Once Google sets the account cookies libgm needs,
/// they are handed to the helper (and from there into the Keychain session).
/// Used when Google asks for a fresh sign-in on a pairing that is still good.
struct GoogleSignInSheet: View {
    var hint: String?
    var onCookies: ([String: String], String?) -> Void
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
                GoogleSignInWebView(hint: hint, onCookies: onCookies,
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

struct GoogleSignInWebView: NSViewRepresentable {
    var hint: String?
    var onCookies: ([String: String], String?) -> Void
    var onError: (String) -> Void
    var onLoading: (Bool) -> Void

    // Google refuses sign-in from views that don't look like a browser; WKWebView
    // is Safari's engine, so present Safari's full user agent.
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private static let noPasskeys = """
        (() => {
          const refuse = () => Promise.reject(new DOMException("Passkeys aren't available here.", "NotSupportedError"));
          try { Object.defineProperty(window, "PublicKeyCredential", { value: undefined, configurable: false }); } catch (e) {}
          try { if (navigator.credentials) { navigator.credentials.get = refuse; navigator.credentials.create = refuse; } } catch (e) {}
        })();
        """
    /// Google's sign-in, coming back to Messages for web; with the remembered
    /// account filled in, so only the password or the phone tap is left.
    static func start(hint: String?) -> URL {
        var parts = URLComponents(string: "https://accounts.google.com/ServiceLogin")!
        parts.queryItems = [URLQueryItem(name: "continue", value: "https://messages.google.com/web/conversations")]
        if let hint, !hint.isEmpty {
            parts.queryItems! += [URLQueryItem(name: "Email", value: hint), URLQueryItem(name: "login_hint", value: hint)]
        }
        return parts.url!
    }

    /// Google's footer (language, help, privacy, terms) is noise in a step this
    /// small; the page's own sign-in controls are left alone.
    private static let tidy = """
        (() => {
          const style = document.createElement("style");
          style.textContent = "footer { display: none !important; }";
          (document.head || document.documentElement).appendChild(style);
        })();
        """

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = SignInSession.store
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // macOS lets only web browsers use passkeys in a web view, so a passkey
        // prompt here fails and leaves Google's page stuck. Telling the page
        // passkeys aren't available makes Google offer a tap on the phone or
        // the password instead.
        config.userContentController.addUserScript(WKUserScript(
            source: Self.noPasskeys, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(WKUserScript(
            source: Self.tidy, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = Self.userAgent
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.webView = webView
        webView.load(URLRequest(url: Self.start(hint: hint)))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        // The jar stays for a retry; SignInSession.reset() empties it. A cookie
        // check still in flight must not pair after the user left.
        coordinator.closed = true
        nsView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: GoogleSignInWebView
        weak var webView: WKWebView?
        private var delivered = false
        var closed = false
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
            guard !delivered, !closed else { return }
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
            // Ask Google whose sign-in this is, so the next step can say so and
            // the next sign-in can start from it. A few seconds at most.
            Task { @MainActor in
                let account = await GoogleAccount.email(cookies: cookies)
                guard !self.closed else { return }
                self.parent.onCookies(byName, account)
            }
        }
    }
}
