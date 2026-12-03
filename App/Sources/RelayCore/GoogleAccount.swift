import Foundation

/// Which Google account a sign-in belongs to, asked of Google with the sign-in's
/// own cookies. Only the email comes back to Relay; nothing is stored here.
public enum GoogleAccount {
    static let listURL = URL(string: "https://accounts.google.com/ListAccounts?gpsia=1&source=ChromiumBrowser&json=standard")!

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
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parseList(data)
    }

    /// The Cookie header a browser would send to `url`: secure cookies whose
    /// domain covers its host.
    static func cookieHeader(_ cookies: [HTTPCookie], for url: URL) -> String {
        guard let host = url.host()?.lowercased() else { return "" }
        return cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            // ".google.com" covers every subdomain; a host-only cookie only its host.
            let matches = domain.hasPrefix(".")
                ? host == String(domain.dropFirst()) || host.hasSuffix(domain)
                : host == domain
            return matches && cookie.isSecure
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
