import Foundation

/// Which Google account a sign-in belongs to, asked of Google with the sign-in's
/// own cookies. Only the email comes back to Relay; nothing is stored here.
public enum GoogleAccount {
    static let listURL = URL(string: "https://accounts.google.com/ListAccounts?gpsia=1&source=ChromiumBrowser&json=standard")!

    /// Google's sign-in, coming back to Messages for web; with the remembered
    /// account filled in, so only the password or the phone tap is left.
    public static func signInURL(hint: String?) -> URL {
        // Encoded by hand: URLComponents leaves "+" alone, and Google reads it as a space.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?/:")
        let encode = { (value: String) in value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        var query = "continue=" + encode("https://messages.google.com/web/conversations")
        if let hint, !hint.isEmpty {
            query += "&Email=" + encode(hint) + "&login_hint=" + encode(hint)
        }
        return URL(string: "https://accounts.google.com/ServiceLogin?" + query)!
    }

    /// The signed-in account's email, or nil if Google doesn't say.
    public static func email(cookies: [HTTPCookie]) async -> String? {
        let header = cookieHeader(cookies, for: listURL)
        guard !header.isEmpty else { return nil }
        var request = URLRequest(url: listURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpShouldHandleCookies = false
        request.setValue(header, forHTTPHeaderField: "Cookie")
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: StayOnAccounts(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parseList(data)
    }

    /// The Cookie header a browser would send to `url` (always https here):
    /// cookies whose domain covers its host and whose path covers its path.
    static func cookieHeader(_ cookies: [HTTPCookie], for url: URL) -> String {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return "" }
        let path = url.path.isEmpty ? "/" : url.path
        return cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            // ".google.com" covers every subdomain; a host-only cookie only its host.
            let domainMatches = domain.hasPrefix(".")
                ? host == String(domain.dropFirst()) || host.hasSuffix(domain)
                : host == domain
            let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
            let pathMatches = path == cookiePath || path.hasPrefix(cookiePath.hasSuffix("/") ? cookiePath : cookiePath + "/")
            return domainMatches && pathMatches
        }
        .map { "\($0.name)=\($0.value)" }
        .joined(separator: "; ")
    }

    /// ListAccounts answers `["gaia.l.a.r", [["gaia.l.a", 1, name, email, ...], ...]]`;
    /// the first entry is the account signed in by default.
    static func parseList(_ data: Data) -> String? {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [Any],
              top.count > 1, let accounts = top[1] as? [Any],
              let first = accounts.first as? [Any], first.count > 3,
              let email = first[3] as? String, email.contains("@") else { return nil }
        return email
    }
}

/// The cookies are set by hand on the request, so a redirect must never carry
/// them anywhere but Google's accounts host.
private final class StayOnAccounts: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme == "https" && request.url?.host() == GoogleAccount.listURL.host() ? request : nil
    }
}
