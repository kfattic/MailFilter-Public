import Foundation

public enum MailKitDropBox {
    public static var groupID: String {
        (Bundle.main.object(forInfoDictionaryKey: "MailFilterAppGroupID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "io.github.kfattic.mailfilter"
    }

    public static var folder: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: groupID)?
            .appendingPathComponent("events", isDirectory: true)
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

    public init(
        messageID: String,
        senderRaw: String,
        subject: String,
        recipientEmails: [String],
        receivedAt: Date
    ) {
        self.messageID = Self.normalizeMessageID(messageID)
        self.senderRaw = senderRaw
        self.subject = subject
        self.recipientEmails = recipientEmails
        self.receivedAt = receivedAt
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
