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
}

public struct ExtensionConfig: Codable, Sendable, Equatable {
    public var settings: FilterSettings
    public var knownSenders: [String]
    public var updatedAt: Date

    public init(settings: FilterSettings, knownSenders: [String], updatedAt: Date = Date()) {
        self.settings = settings
        self.knownSenders = knownSenders
        self.updatedAt = updatedAt
    }

    public func resolvedSettings() -> FilterSettings {
        var copy = settings
        copy.knownSenders = Set(knownSenders)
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

    public static func configURL(in container: URL? = nil) -> URL? {
        (container ?? containerFolder)?.appendingPathComponent("config.json")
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

    public static func drainEvents(from directory: URL? = nil) -> [MailKitIncomingEvent] {
        guard let dir = directory ?? folder,
              let files = try? FileManager.default.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var events: [MailKitIncomingEvent] = []
        for file in files where file.pathExtension == "json" {
            defer { try? FileManager.default.removeItem(at: file) }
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

    public init(
        messageID: String,
        senderRaw: String,
        subject: String,
        recipientEmails: [String],
        receivedAt: Date,
        snippet: String? = nil,
        precomputedDecision: FilterDecision? = nil
    ) {
        self.messageID = Self.normalizeMessageID(messageID)
        self.senderRaw = senderRaw
        self.subject = subject
        self.recipientEmails = recipientEmails
        self.receivedAt = receivedAt
        self.snippet = snippet
        self.precomputedDecision = precomputedDecision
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
