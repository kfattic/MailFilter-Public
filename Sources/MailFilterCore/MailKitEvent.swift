import CryptoKit
import Foundation

public enum AccountMatcher {
    public static func matchAccount(for recipientEmails: [String], in accounts: [AccountConfig]) -> AccountConfig? {
        let enabled = accounts.filter(\.enabled)
        let recips = recipientEmails.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        for r in recips where !r.isEmpty {
            if let exact = enabled.first(where: { $0.emailHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == r }) {
                return exact
            }
        }
        for r in recips where !r.isEmpty {
            if let domain = r.split(separator: "@").last.map(String.init), !domain.isEmpty {
                if let match = enabled.first(where: {
                    let hintDomain = $0.emailHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: "@").last.map(String.init) ?? ""
                    return !hintDomain.isEmpty && hintDomain == domain
                }) {
                    return match
                }
            }
        }
        return enabled.count == 1 ? enabled.first : nil
    }

    public static func isNativeJunkFolder(_ folder: String) -> Bool {
        let low = folder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return low == "junk" || low == "junk email" || low == "spam"
    }

    /// 1.5.14: "Archive" uses MailKit's native archive move (instant, and unlike Junk it does not
    /// teach the mail server's spam filter to junk the sender before MailFilter sees it).
    public static func isNativeArchiveFolder(_ folder: String) -> Bool {
        folder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "archive"
    }

    /// Native MailKit move for a destination folder, or nil when the main app must move it.
    public static func nativeMoveKind(_ folder: String) -> String? {
        if isNativeArchiveFolder(folder) { return "archive" }
        if isNativeJunkFolder(folder) { return "junk" }
        return nil
    }
}

public struct ExtensionConfig: Codable, Sendable, Equatable {
    public var settings: FilterSettings
    public var knownSenderHashes: [String]
    public var knownSenders: [String]?
    public var updatedAt: Date

    public init(
        settings: FilterSettings,
        knownSenderHashes: [String] = [],
        knownSenders: [String]? = nil,
        updatedAt: Date = Date()
    ) {
        self.settings = settings
        self.knownSenderHashes = knownSenderHashes
        self.knownSenders = knownSenders
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case settings, knownSenderHashes, knownSenders, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try c.decode(FilterSettings.self, forKey: .settings)
        knownSenderHashes = (try? c.decodeIfPresent([String].self, forKey: .knownSenderHashes)) ?? []
        knownSenders = try? c.decodeIfPresent([String].self, forKey: .knownSenders)
        updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? Date()
    }

    public func resolvedSettings() -> FilterSettings {
        var copy = settings
        var hashes = Set(knownSenderHashes)
        if let legacy = knownSenders {
            for addr in legacy {
                let h = MailKitDropBox.hashEmail(addr)
                if !h.isEmpty { hashes.insert(h) }
            }
        }
        copy.knownSenderHashes = hashes
        copy.knownSenders = []
        return copy
    }
}

public enum MailKitDropBox {
    public static var groupID: String {
        (Bundle.main.object(forInfoDictionaryKey: "MailFilterAppGroupID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "io.github.kfattic.mailfilter"
    }

    public static var containerFolder: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: groupID)
    }

    public static var folder: URL? {
        containerFolder?.appendingPathComponent("events", isDirectory: true)
    }

    public static func hashEmail(_ email: String) -> String {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return "" }
        let digest = SHA256.hash(data: Data(clean.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func configURL(in container: URL? = nil) -> URL? {
        (container ?? containerFolder)?.appendingPathComponent("config.json")
    }

    public static func heartbeatURL(in container: URL? = nil) -> URL? {
        (container ?? containerFolder)?.appendingPathComponent("heartbeat")
    }

    @discardableResult
    public static func writeHeartbeat(now: Date = Date(), to container: URL? = nil) -> Bool {
        guard let url = heartbeatURL(in: container) else { return false }
        let stamp = ISO8601DateFormatter().string(from: now)
        guard let data = stamp.data(using: .utf8) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    public static func clearHeartbeat(in container: URL? = nil) {
        guard let url = heartbeatURL(in: container) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    public static func isAppAlive(maxAge: TimeInterval = 15 * 60, now: Date = Date(), in container: URL? = nil) -> Bool {
        guard let url = heartbeatURL(in: container),
              let data = try? Data(contentsOf: url),
              let stamp = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let date = ISO8601DateFormatter().date(from: stamp) else {
            return false
        }
        return now.timeIntervalSince(date) <= maxAge
    }

    @discardableResult
    public static func writeConfig(_ config: ExtensionConfig, to container: URL? = nil) -> Bool {
        guard let url = configURL(in: container) else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(config) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    public static func readConfig(from container: URL? = nil) -> ExtensionConfig? {
        guard let url = configURL(in: container),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ExtensionConfig.self, from: data)
    }

    @discardableResult
    public static func writeEvent(_ event: MailKitIncomingEvent, to directory: URL? = nil) -> Bool {
        guard let dir = directory ?? folder,
              let json = event.encodedJSONString(),
              let data = json.data(using: .utf8) else {
            return false
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(UUID().uuidString).json")
            try data.write(to: file, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch {
            return false
        }
    }

    public static func drainEvents(from directory: URL? = nil, maxAge: TimeInterval = 24 * 3600, now: Date = Date()) -> [MailKitIncomingEvent] {
        guard let dir = directory ?? folder,
              let files = try? FileManager.default.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: [.contentModificationDateKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var events: [MailKitIncomingEvent] = []
        for file in files where file.pathExtension == "json" {
            defer { try? FileManager.default.removeItem(at: file) }
            if let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               now.timeIntervalSince(mtime) > maxAge {
                continue
            }
            guard let data = try? Data(contentsOf: file),
                  let json = String(data: data, encoding: .utf8),
                  let event = MailKitIncomingEvent.decode(from: json) else {
                continue
            }
            events.append(event)
        }
        return events.sorted { $0.receivedAt < $1.receivedAt }
    }
}

public struct MailKitIncomingEvent: Codable, Sendable, Equatable {
    public static let notificationName = Notification.Name("io.github.kfattic.mailfilter.incoming")

    public var messageID: String
    public var senderRaw: String
    public var subject: String
    public var recipientEmails: [String]
    public var receivedAt: Date
    public var snippet: String?
    public var precomputedDecision: FilterDecision?
    public var unsubscribeInfo: UnsubscribeInfo?
    public var serverJunkFolder: String?
    /// Claude J1: true only when the receiving server's Authentication-Results show DMARC (or aligned DKIM) pass for the From domain.
    public var senderAuthenticated: Bool?

    public init(
        messageID: String,
        senderRaw: String,
        subject: String,
        recipientEmails: [String],
        receivedAt: Date,
        snippet: String? = nil,
        precomputedDecision: FilterDecision? = nil,
        unsubscribeInfo: UnsubscribeInfo? = nil,
        serverJunkFolder: String? = nil,
        senderAuthenticated: Bool? = nil
    ) {
        self.messageID = Self.normalizeMessageID(messageID)
        self.senderRaw = senderRaw
        self.subject = subject
        self.recipientEmails = recipientEmails
        self.receivedAt = receivedAt
        self.snippet = snippet
        self.precomputedDecision = precomputedDecision
        self.unsubscribeInfo = unsubscribeInfo
        self.serverJunkFolder = serverJunkFolder
        self.senderAuthenticated = senderAuthenticated
    }

    /// Claude J1: reads only the topmost Authentication-Results header (added by the receiving server; lower ones
    /// can be forged by the sender). Passes on `dmarc=pass` aligned to the From domain, or `dkim=pass` signed by it.
    public static func isSenderAuthenticated(headers: [String: [String]]?, senderRaw: String) -> Bool {
        guard let headers else { return false }
        guard let top = headers.first(where: { $0.key.caseInsensitiveCompare("authentication-results") == .orderedSame })?
            .value.first else { return false }
        return isSenderAuthenticated(authResults: [top], senderRaw: senderRaw)
    }

    /// 1.5.20: the Authentication-Results lines the receiving server added: the first A-R header and the
    /// A-R / Received-SPF / ARC-* headers right after it. iCloud adds five (bimi, arc, dmarc, dkim, spf) and the
    /// first is BIMI, so "top header only" never verified an iCloud sender. Headers a sender forges sit lower,
    /// after other hops' Received lines, so they are never in this block.
    public static func trustedAuthenticationResults(rawHeaders: String) -> [String] {
        var unfolded: [String] = []
        for line in rawHeaders.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            if let first = line.first, first == " " || first == "\t", !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
            } else if !line.isEmpty {
                unfolded.append(line)
            }
        }
        var out: [String] = []
        var inBlock = false
        for line in unfolded {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if name == "authentication-results" {
                inBlock = true
                out.append(value)
            } else if inBlock {
                if name == "received-spf" || name.hasPrefix("arc-") { continue }
                break
            }
        }
        return out
    }

    /// 1.5.21 J2b: the authserv-id of an Authentication-Results value: the host before the first ";"
    /// ("mx.microsoft.com 1; spf=…" -> "mx.microsoft.com").
    public static func authservID(of value: String) -> String {
        let head = value.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return head.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map { $0.lowercased() } ?? ""
    }

    /// 1.5.21 J2b: the authserv-ids an account's own receiving server stamps on most Inbox mail. `samples` holds the
    /// trusted-block lines of each sampled message (empty when it had none). A server that adds no
    /// Authentication-Results gives no id, so nothing from that account is ever "verified" (a sender could forge one).
    public static func learnAuthservIDs(samples: [[String]], minSamples: Int = 8, minShare: Double = 0.6) -> [String] {
        guard samples.count >= minSamples else { return [] }
        var counts: [String: Int] = [:]
        for lines in samples {
            for id in Set(lines.map { authservID(of: $0) }) where !id.isEmpty { counts[id, default: 0] += 1 }
        }
        let need = Int((Double(samples.count) * minShare).rounded(.up))
        return counts.filter { $0.value >= need }.map(\.key).sorted()
    }

    /// 1.5.21 J2b: verified only by lines stamped with the account's own server authserv-id.
    public static func isSenderAuthenticated(authResults: [String], senderRaw: String, trustedAuthservIDs: Set<String>) -> Bool {
        guard !trustedAuthservIDs.isEmpty else { return false }
        let own = authResults.filter { trustedAuthservIDs.contains(authservID(of: $0)) }
        return isSenderAuthenticated(authResults: own, senderRaw: senderRaw)
    }

    /// Passes on `dmarc=pass` aligned to the From domain, or `dkim=pass` signed by it, in any of `authResults`.
    public static func isSenderAuthenticated(authResults: [String], senderRaw: String) -> Bool {
        let fromDomain = SenderParser.parse(senderRaw).email.split(separator: "@").last.map { $0.lowercased() } ?? ""
        guard !fromDomain.isEmpty else { return false }
        return authResults.contains { isAuthenticated(line: $0.lowercased(), fromDomain: fromDomain) }
    }

    private static func isAuthenticated(line top: String, fromDomain: String) -> Bool {
        let clauses = top.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        func props(_ clause: String) -> [String: String] {
            var out: [String: String] = [:]
            for token in clause.components(separatedBy: .whitespacesAndNewlines) {
                let kv = token.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { out[kv[0]] = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"();,@")) }
            }
            return out
        }
        for clause in clauses {
            let p = props(clause)
            if p["dmarc"] == "pass", let from = p["header.from"], from == fromDomain { return true }
            if p["dkim"] == "pass" {
                if let d = p["header.d"], d == fromDomain { return true }
                if let i = p["header.i"], i.hasSuffix(fromDomain) && (i == fromDomain || i.hasSuffix("." + fromDomain) || i.hasSuffix("@" + fromDomain)) { return true }
            }
        }
        return false
    }

    public static func detectServerJunkFolder(headers: [String: [String]]?) -> String? {
        guard let headers else { return nil }
        for (key, values) in headers {
            if key.caseInsensitiveCompare("x-apple-movetofolder") == .orderedSame,
               let first = values.first?.trimmingCharacters(in: .whitespacesAndNewlines),
               AccountMatcher.isNativeJunkFolder(first) {
                return first
            }
        }
        for (key, values) in headers {
            if key.caseInsensitiveCompare("x-apple-action") == .orderedSame,
               let first = values.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               first == "junk" || first.contains("/junk") {
                return "Junk"
            }
        }
        return nil
    }

    public static func normalizeMessageID(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func encodedJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decode(from jsonString: String) -> MailKitIncomingEvent? {
        guard let data = jsonString.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MailKitIncomingEvent.self, from: data)
    }
}
