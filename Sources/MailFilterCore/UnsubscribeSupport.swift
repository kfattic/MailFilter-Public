import Foundation

public struct UnsubscribeInfo: Codable, Equatable, Hashable, Sendable {
    public var httpURL: String?
    public var mailtoURL: String?
    public var supportsOneClick: Bool

    public init(httpURL: String? = nil, mailtoURL: String? = nil, supportsOneClick: Bool = false) {
        self.httpURL = httpURL
        self.mailtoURL = mailtoURL
        self.supportsOneClick = supportsOneClick
    }
}

public enum SubscriptionStatus: String, Codable, Sendable {
    case active
    case unsubscribed
    case returnedAfterFirstTry
    case ignoresUnsubscribe
}

public struct SubscriptionRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String { senderEmail }
    public var senderEmail: String
    public var senderName: String
    public var accountTag: String
    public var unsubscribe: UnsubscribeInfo
    public var seenCount: Int
    public var filteredCount: Int
    public var lastSeenAt: Date
    public var unsubscribeAttempts: Int
    public var lastUnsubscribedAt: Date?
    public var emailsAfterUnsubscribe: Int
    public var status: SubscriptionStatus

    public init(
        senderEmail: String,
        senderName: String,
        accountTag: String,
        unsubscribe: UnsubscribeInfo,
        seenCount: Int = 1,
        filteredCount: Int = 0,
        lastSeenAt: Date = Date(),
        unsubscribeAttempts: Int = 0,
        lastUnsubscribedAt: Date? = nil,
        emailsAfterUnsubscribe: Int = 0,
        status: SubscriptionStatus = .active
    ) {
        self.senderEmail = senderEmail
        self.senderName = senderName
        self.accountTag = accountTag
        self.unsubscribe = unsubscribe
        self.seenCount = seenCount
        self.filteredCount = filteredCount
        self.lastSeenAt = lastSeenAt
        self.unsubscribeAttempts = unsubscribeAttempts
        self.lastUnsubscribedAt = lastUnsubscribedAt
        self.emailsAfterUnsubscribe = emailsAfterUnsubscribe
        self.status = status
    }
}

public enum UnsubscribeAttemptResult: Equatable, Sendable {
    case oneClickSent
    case openURL(URL)
    case failed(String)
}

public enum UnsubscribeSupport {
    /// Parses RFC 2369 `List-Unsubscribe` and RFC 8058 `List-Unsubscribe-Post` headers.
    /// Accepts only `https://` and `mailto:` targets.
    public static func parse(listUnsubscribe: String?, listUnsubscribePost: String?) -> UnsubscribeInfo? {
        guard let raw = listUnsubscribe?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        var httpsTarget: String?
        var mailtoTarget: String?

        var idx = raw.startIndex
        while let open = raw[idx...].firstIndex(of: "<"),
              let close = raw[open...].firstIndex(of: ">") {
            let inside = String(raw[raw.index(after: open)..<close])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = inside.lowercased()
            if lower.hasPrefix("https://"), URL(string: inside) != nil, httpsTarget == nil {
                httpsTarget = inside
            } else if lower.hasPrefix("mailto:"), URL(string: inside) != nil, mailtoTarget == nil {
                mailtoTarget = inside
            }
            idx = raw.index(after: close)
        }

        guard httpsTarget != nil || mailtoTarget != nil else { return nil }
        let postLower = listUnsubscribePost?.lowercased() ?? ""
        let oneClick = (httpsTarget != nil) && postLower.contains("list-unsubscribe=one-click")
        return UnsubscribeInfo(httpURL: httpsTarget, mailtoURL: mailtoTarget, supportsOneClick: oneClick)
    }

    /// Claude U1: ephemeral, cookie-free, cache-free session that only follows same-host HTTPS redirects.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: SameHostHTTPSRedirectDelegate(), delegateQueue: nil)
    }()

    public static func performUnsubscribe(_ info: UnsubscribeInfo) async -> UnsubscribeAttemptResult {
        if info.supportsOneClick, let urlStr = info.httpURL, let url = URL(string: urlStr) {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("List-Unsubscribe=One-Click".utf8)
            do {
                let (_, response) = try await Self.session.data(for: req)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    return .oneClickSent
                }
                return .openURL(url)
            } catch {
                return .openURL(url)
            }
        }
        if let urlStr = info.httpURL, let url = URL(string: urlStr) {
            return .openURL(url)
        }
        if let mailStr = info.mailtoURL, let url = URL(string: mailStr) {
            return .openURL(url)
        }
        return .failed("No valid unsubscribe link")
    }
}

/// Allows a redirect only when it stays on HTTPS and on the original host; otherwise the redirect is not followed.
final class SameHostHTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        let sameHost = request.url?.host?.lowercased() == task.originalRequest?.url?.host?.lowercased()
        let isHTTPS = request.url?.scheme?.lowercased() == "https"
        return (sameHost && isHTTPS) ? request : nil
    }
}
