import Foundation

public struct AccountConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public var emailHint: String
    public var enabled: Bool
    public var destinationFolder: String
    public var availableFolders: [String]

    public init(
        id: String,
        displayName: String,
        emailHint: String = "",
        enabled: Bool = true,
        destinationFolder: String = "Filtered",
        availableFolders: [String] = ["Filtered"]
    ) {
        self.id = id
        self.displayName = displayName
        self.emailHint = emailHint
        self.enabled = enabled
        self.destinationFolder = destinationFolder
        self.availableFolders = availableFolders
    }

    public var shortTag: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Mail" }
        let firstWord = trimmed.split(separator: " ").first.map(String.init) ?? trimmed
        return String(firstWord.prefix(10))
    }
}

public struct FilterRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var details: String
    public var enabled: Bool

    public init(id: UUID = UUID(), title: String, details: String, enabled: Bool = true) {
        self.id = id
        self.title = title
        self.details = details
        self.enabled = enabled
    }

    public static let defaults: [FilterRule] = [
        FilterRule(
            title: "Cold vendor sales & product pitches",
            details: "Outreach emails asking for demos, quotes, or calls"
        ),
        FilterRule(
            title: "Marketing promos, coupons & retail blasts",
            details: "Store sales, promo codes, and bulk marketing"
        ),
        FilterRule(
            title: "Optional newsletters & mass FYI digests",
            details: "Weekly roundups and non-urgent mailing lists"
        ),
        FilterRule(
            title: "Automated SaaS updates I didn't request",
            details: "Generic feature announcements and webinars"
        ),
    ]
}

public enum TrainingVerdict: String, Codable, Equatable, Sendable {
    case keep
    case filter
}

public struct TrainedExample: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var sender: String
    public var subject: String
    public var verdict: TrainingVerdict
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        sender: String,
        subject: String,
        verdict: TrainingVerdict,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sender = sender
        self.subject = subject
        self.verdict = verdict
        self.createdAt = createdAt
    }
}

public struct SenderNote: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var sender: String
    public var displayName: String
    public var note: String
    public var createdAt: Date
    public var updatedAt: Date
    /// Claude R1: explicit "Filter after" age limit in days, set by the picker. 0 = Off.
    /// nil = saved before 1.5.11; migrated once at load from the old text parse.
    public var retentionDays: Int?

    public init(
        id: UUID = UUID(),
        sender: String,
        displayName: String = "",
        note: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        retentionDays: Int? = nil
    ) {
        self.id = id
        self.sender = sender
        self.displayName = displayName
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.retentionDays = retentionDays
    }
}

public enum DecisionStatus: String, Codable, Equatable, Sendable {
    case wouldMove
    case moved
    case kept
    case undone
    case error

    public var badgeLabel: String {
        switch self {
        case .wouldMove: return "Would Move"
        case .moved: return "Moved"
        case .kept: return "Kept"
        case .undone: return "Restored"
        case .error: return "Queued"
        }
    }

    public func displayLabel(dryRun: Bool, isMoving: Bool = false) -> String {
        switch self {
        case .wouldMove, .error:
            if isMoving { return "Moving…" }
            return dryRun ? "Would Move" : "Queued"
        case .moved: return "Moved"
        case .kept: return "Kept"
        case .undone: return "Restored"
        }
    }

    public var isFilteredOrWouldMove: Bool {
        self == .wouldMove || self == .moved
    }
}

// Note: All new stored properties on Codable models below must remain Optional (or use custom
// decodeIfPresent) so existing state.json files load safely across app versions.
public struct FilterDecision: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var messageID: String
    public var accountName: String
    public var accountTag: String
    public var senderName: String
    public var senderEmail: String
    public var subject: String
    public var receivedAt: Date
    public var status: DecisionStatus
    public var matchedRule: String?
    public var reason: String
    public var confidence: Int
    public var destinationFolder: String
    public var processedAt: Date
    public var userOverride: Bool?
    public var engineUsed: String?
    public var latencyMs: Int?
    public var decisionNote: String?
    public var autoMoveAttempts: Int?
    public var autoMoveFirstTry: Date?
    public var restoreAttempts: Int?
    public var restoreFirstTry: Date?
    public var notFoundInInbox: Bool?
    public var usedNuancedContext: Bool?

    public var logRef: String {
        String(id.uuidString.prefix(8))
    }

    public var isUserOverridden: Bool {
        if userOverride == true || status == .undone { return true }
        let r = reason.lowercased()
        return r.contains("by you") || r.hasPrefix("restored to inbox") || r.hasPrefix("kept & allowed")
    }

    public var isUserFiltered: Bool {
        userOverride == true && status == .wouldMove
    }

    public var isActivelyQueued: Bool {
        (status == .wouldMove || status == .error) && notFoundInInbox != true
    }

    public init(
        id: UUID = UUID(),
        messageID: String,
        accountName: String,
        accountTag: String,
        senderName: String,
        senderEmail: String,
        subject: String,
        receivedAt: Date,
        status: DecisionStatus,
        matchedRule: String?,
        reason: String,
        confidence: Int,
        destinationFolder: String,
        processedAt: Date = Date(),
        userOverride: Bool? = nil,
        engineUsed: String? = nil,
        latencyMs: Int? = nil,
        decisionNote: String? = nil,
        autoMoveAttempts: Int? = nil,
        autoMoveFirstTry: Date? = nil,
        restoreAttempts: Int? = nil,
        restoreFirstTry: Date? = nil,
        notFoundInInbox: Bool? = nil,
        usedNuancedContext: Bool? = nil
    ) {
        self.id = id
        self.messageID = messageID
        self.accountName = accountName
        self.accountTag = accountTag
        self.senderName = senderName
        self.senderEmail = senderEmail
        self.subject = subject
        self.receivedAt = receivedAt
        self.status = status
        self.matchedRule = matchedRule
        self.reason = reason
        self.confidence = confidence
        self.destinationFolder = destinationFolder
        self.processedAt = processedAt
        self.userOverride = userOverride
        self.engineUsed = engineUsed
        self.latencyMs = latencyMs
        self.decisionNote = decisionNote
        self.autoMoveAttempts = autoMoveAttempts
        self.autoMoveFirstTry = autoMoveFirstTry
        self.restoreAttempts = restoreAttempts
        self.restoreFirstTry = restoreFirstTry
        self.notFoundInInbox = notFoundInInbox
        self.usedNuancedContext = usedNuancedContext
    }
}

public struct IncomingMessage: Equatable, Sendable {
    public var messageID: String
    public var accountName: String
    public var senderRaw: String
    public var senderName: String
    public var senderEmail: String
    public var subject: String
    public var snippet: String
    public var receivedAt: Date
    public var wasRepliedTo: Bool

    public init(
        messageID: String,
        accountName: String,
        senderRaw: String,
        senderName: String,
        senderEmail: String,
        subject: String,
        snippet: String,
        receivedAt: Date,
        wasRepliedTo: Bool
    ) {
        self.messageID = messageID
        self.accountName = accountName
        self.senderRaw = senderRaw
        self.senderName = senderName
        self.senderEmail = senderEmail
        self.subject = subject
        self.snippet = snippet
        self.receivedAt = receivedAt
        self.wasRepliedTo = wasRepliedTo
    }
}

internal struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

public struct FilterSettings: Codable, Equatable, Sendable {
    public var dryRun: Bool
    public var paused: Bool
    public var pollIntervalSeconds: Int
    public var protectRepliedThreads: Bool
    public var ollamaFallbackEnabled: Bool
    public var ollamaModel: String
    public var maxMessagesPerAccount: Int
    public var maxAgeHours: Int
    public var includeMessageBody: Bool
    public var accounts: [AccountConfig]
    public var rules: [FilterRule]
    public var alwaysAllow: [String]
    public var alwaysFilterSenders: [String]
    public var nuancedDomains: [String]
    public var trainedExamples: [TrainedExample]
    public var senderNotes: [SenderNote]
    public var excludedContactEmails: [String]
    public var subscriptions: [SubscriptionRecord]
    /// Memory-only known correspondents (Contacts); shared with MailKit extension as SHA-256 hashes via config.json.
    public var knownSenders: Set<String> = []
    public var knownSenderHashes: Set<String> = []

    public init(
        dryRun: Bool = true,
        paused: Bool = false,
        pollIntervalSeconds: Int = 60,
        protectRepliedThreads: Bool = true,
        ollamaFallbackEnabled: Bool = false,
        ollamaModel: String = "llama3.2",
        maxMessagesPerAccount: Int = 25,
        maxAgeHours: Int = 72,
        includeMessageBody: Bool = false,
        accounts: [AccountConfig] = [],
        rules: [FilterRule] = FilterRule.defaults,
        alwaysAllow: [String] = [],
        alwaysFilterSenders: [String] = [],
        nuancedDomains: [String] = [],
        trainedExamples: [TrainedExample] = [],
        senderNotes: [SenderNote] = [],
        excludedContactEmails: [String] = [],
        subscriptions: [SubscriptionRecord] = [],
        knownSenders: Set<String> = [],
        knownSenderHashes: Set<String> = []
    ) {
        self.dryRun = dryRun
        self.paused = paused
        self.pollIntervalSeconds = pollIntervalSeconds
        self.protectRepliedThreads = protectRepliedThreads
        self.ollamaFallbackEnabled = ollamaFallbackEnabled
        self.ollamaModel = ollamaModel
        self.maxMessagesPerAccount = maxMessagesPerAccount
        self.maxAgeHours = maxAgeHours
        self.includeMessageBody = includeMessageBody
        self.accounts = accounts
        self.rules = rules
        self.alwaysAllow = alwaysAllow
        self.alwaysFilterSenders = alwaysFilterSenders
        self.nuancedDomains = nuancedDomains
        self.trainedExamples = trainedExamples
        self.senderNotes = senderNotes
        self.excludedContactEmails = excludedContactEmails
        self.subscriptions = subscriptions
        self.knownSenders = knownSenders
        self.knownSenderHashes = knownSenderHashes
    }

    enum CodingKeys: String, CodingKey {
        case dryRun, paused, pollIntervalSeconds, protectRepliedThreads
        case ollamaFallbackEnabled, ollamaModel, maxMessagesPerAccount
        case maxAgeHours, includeMessageBody, accounts, rules, alwaysAllow, alwaysFilterSenders, nuancedDomains, trainedExamples, senderNotes, excludedContactEmails, subscriptions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? true
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        pollIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .pollIntervalSeconds) ?? 60
        protectRepliedThreads = try c.decodeIfPresent(Bool.self, forKey: .protectRepliedThreads) ?? true
        ollamaFallbackEnabled = try c.decodeIfPresent(Bool.self, forKey: .ollamaFallbackEnabled) ?? false
        ollamaModel = try c.decodeIfPresent(String.self, forKey: .ollamaModel) ?? "llama3.2"
        maxMessagesPerAccount = try c.decodeIfPresent(Int.self, forKey: .maxMessagesPerAccount) ?? 25
        maxAgeHours = try c.decodeIfPresent(Int.self, forKey: .maxAgeHours) ?? 72
        includeMessageBody = try c.decodeIfPresent(Bool.self, forKey: .includeMessageBody) ?? false
        accounts = ((try? c.decodeIfPresent([Lossy<AccountConfig>].self, forKey: .accounts)) ?? []).compactMap(\.value)
        rules = ((try? c.decodeIfPresent([Lossy<FilterRule>].self, forKey: .rules)) ?? []).compactMap(\.value)
        alwaysAllow = try c.decodeIfPresent([String].self, forKey: .alwaysAllow) ?? []
        alwaysFilterSenders = try c.decodeIfPresent([String].self, forKey: .alwaysFilterSenders) ?? []
        nuancedDomains = try c.decodeIfPresent([String].self, forKey: .nuancedDomains) ?? []
        trainedExamples = ((try? c.decodeIfPresent([Lossy<TrainedExample>].self, forKey: .trainedExamples)) ?? []).compactMap(\.value)
        senderNotes = ((try? c.decodeIfPresent([Lossy<SenderNote>].self, forKey: .senderNotes)) ?? []).compactMap(\.value)
        excludedContactEmails = try c.decodeIfPresent([String].self, forKey: .excludedContactEmails) ?? []
        subscriptions = ((try? c.decodeIfPresent([Lossy<SubscriptionRecord>].self, forKey: .subscriptions)) ?? []).compactMap(\.value)
        knownSenders = []
        knownSenderHashes = []
    }
}

public enum AppAlertSeverity: String, Sendable, Equatable {
    case warning
    case critical
}

public struct AppAlert: Sendable, Equatable, Identifiable {
    public var id: String
    public var severity: AppAlertSeverity
    public var title: String
    public var detail: String
    public var technicalDetail: String
    public var accountTag: String?
    public var canRetry: Bool
    public var canOpenMail: Bool
    public var firstSeenAt: Date

    public init(
        id: String,
        severity: AppAlertSeverity,
        title: String,
        detail: String,
        technicalDetail: String,
        accountTag: String? = nil,
        canRetry: Bool = true,
        canOpenMail: Bool = false,
        firstSeenAt: Date = Date()
    ) {
        self.id = id
        self.severity = severity
        self.title = title
        self.detail = detail
        self.technicalDetail = technicalDetail
        self.accountTag = accountTag
        self.canRetry = canRetry
        self.canOpenMail = canOpenMail
        self.firstSeenAt = firstSeenAt
    }

    public static func friendly(accountTag: String?, rawError: String, firstSeenAt: Date = Date()) -> AppAlert {
        let low = rawError.lowercased()
        let acctLabel = accountTag.map { "\($0) Mail" } ?? "Apple Mail"

        if low.contains("not running") || low.contains("-600") {
            return AppAlert(
                id: "mail-not-running",
                severity: .critical,
                title: "Apple Mail is not running",
                detail: "MailFilter cannot check or move messages while Mail.app is quit.",
                technicalDetail: rawError,
                accountTag: nil,
                canRetry: false,
                canOpenMail: true,
                firstSeenAt: firstSeenAt
            )
        }

        if low.contains("not authorized") || low.contains("-1743") || low.contains("not permitted") {
            return AppAlert(
                id: "automation-denied",
                severity: .critical,
                title: "Mail Automation permission needed",
                detail: "Allow MailFilter to control Mail.app under System Settings → Privacy & Security → Automation.",
                technicalDetail: rawError,
                accountTag: accountTag,
                canRetry: true,
                canOpenMail: false,
                firstSeenAt: firstSeenAt
            )
        }

        if low.contains("appleevent timed out") || low.contains("timed out") || low.contains("-1712") {
            return AppAlert(
                id: "timeout-\(accountTag ?? "mail")",
                severity: .warning,
                title: "\(acctLabel) didn't respond (timed out)",
                detail: "Mail.app is busy syncing or moving messages. Pending moves will retry automatically.",
                technicalDetail: rawError,
                accountTag: accountTag,
                canRetry: true,
                canOpenMail: false,
                firstSeenAt: firstSeenAt
            )
        }

        return AppAlert(
            id: "error-\(accountTag ?? "mail")",
            severity: .warning,
            title: "\(acctLabel) returned an error",
            detail: "Automatic retries remain active. Click Retry Now or inspect the log.",
            technicalDetail: rawError,
            accountTag: accountTag,
            canRetry: true,
            canOpenMail: false,
            firstSeenAt: firstSeenAt
        )
    }
}

public struct PersistedState: Codable, Equatable, Sendable {
    public var settings: FilterSettings
    public var decisions: [FilterDecision]
    public var seenMessageIDs: [String]
    public var lastScanDate: Date?
    /// 1.5.15 Junk check: wanted mail found in the server's Junk folder, waiting for Rescue / Leave.
    public var junkFindings: [FilterDecision]?
    /// 1.5.15 Junk check: last completed check per account id.
    public var junkLastCheck: [String: Date]?
    /// 1.5.15 Junk check: Junk message ids already classified (each is checked once).
    public var checkedJunkIDs: [String]?
    /// 1.5.21 J2b: per account id, the authserv-ids its own receiving server stamps on Authentication-Results.
    public var authservIDs: [String: [String]]?

    public init(
        settings: FilterSettings = FilterSettings(),
        decisions: [FilterDecision] = [],
        seenMessageIDs: [String] = [],
        lastScanDate: Date? = nil,
        junkFindings: [FilterDecision]? = nil,
        junkLastCheck: [String: Date]? = nil,
        checkedJunkIDs: [String]? = nil,
        authservIDs: [String: [String]]? = nil
    ) {
        self.settings = settings
        self.decisions = decisions
        self.seenMessageIDs = seenMessageIDs
        self.lastScanDate = lastScanDate
        self.junkFindings = junkFindings
        self.junkLastCheck = junkLastCheck
        self.checkedJunkIDs = checkedJunkIDs
        self.authservIDs = authservIDs
    }
}

/// 1.5.15: which Junk mail to check on each scan.
public enum JunkCheck {
    /// 1.5.20: how a classification of a server-Junk message is treated.
    public enum Verdict: Equatable, Sendable {
        case wanted        // list under Found in Junk
        case needsAuth     // kept only because of the From address / subject rule: list only if the sender is verified
        case leave         // stays in Junk, counted only
    }
    /// AI keeps below this confidence stay in Junk (Junk is the most adversarial mail the AI sees).
    public static let minAIConfidence = 85

    public static func verdict(for result: ClassificationResult) -> Verdict {
        if result.shouldFilter { return .leave }
        if result.engineUsed == "Rule Bypass" {
            // Replied-thread status comes from Mail, not the message, so it can't be faked.
            return result.reason == "Replied thread protected" ? .wanted : .needsAuth
        }
        let reason = result.reason.lowercased()
        if reason.contains("declined") || reason.contains("no enabled rule matched") || reason.contains("low confidence") || result.traceNote.contains("error=") { return .leave }
        return result.confidence >= minAIConfidence ? .wanted : .leave
    }

    /// iCloud deletes Junk after 30 days, so never look further back than that.
    public static let maxDays = 30
    /// Re-check a day of overlap in case the server files mail late.
    public static let overlapDays = 1
    /// 1.5.24 (review): automatic scans check Junk at most this often; Scan Now always checks.
    public static let autoIntervalSeconds: TimeInterval = 3600
    /// Most Junk emails classified per account per scan (the rest wait for the next scan).
    public static let perScanLimit = 40

    public static func windowStart(lastCheck: Date?, now: Date = Date()) -> Date {
        let floor = now.addingTimeInterval(-Double(maxDays) * 86_400)
        guard let lastCheck else { return floor }
        return max(floor, lastCheck.addingTimeInterval(-Double(overlapDays) * 86_400))
    }

    /// The account's server Junk mailbox ("Junk", "Junk Email", "Spam"), if Mail reported one.
    public static func junkFolder(for account: AccountConfig) -> String? {
        for preferred in ["Junk", "Junk Email", "Spam"] {
            if let hit = account.availableFolders.first(where: { $0.caseInsensitiveCompare(preferred) == .orderedSame }) {
                return hit
            }
        }
        return nil
    }
}

/// 1.5.29: Widen Inbox scan lookback + fetch limit after sleep/offline gaps so missed mail is caught automatically.
public enum InboxCatchUp {
    public static let maxDays = 30
    public static let overlapHours = 6
    public static let minGapHours = 2
    public static let catchUpFetchLimit = 150

    public static func parameters(
        lastActive: Date?,
        maxAgeHours: Int,
        maxMessagesPerAccount: Int,
        manual: Bool,
        forceCatchUp: Bool = false,
        now: Date = Date()
    ) -> (maxAgeHours: Int, fetchLimit: Int, isCatchUp: Bool) {
        let gapHours = lastActive.map { max(0, now.timeIntervalSince($0) / 3600.0) } ?? 0
        let shouldCatchUp = (gapHours >= Double(minGapHours) && gapHours > Double(maxAgeHours))
            || (forceCatchUp && gapHours >= Double(minGapHours))
        if shouldCatchUp {
            let effectiveHours = max(maxAgeHours, min(maxDays * 24, Int(ceil(gapHours)) + overlapHours))
            let effectiveLimit = min(200, max(maxMessagesPerAccount, catchUpFetchLimit))
            return (effectiveHours, effectiveLimit, true)
        }
        let normalLimit = manual ? maxMessagesPerAccount : min(maxMessagesPerAccount, 15)
        return (maxAgeHours, normalLimit, false)
    }
}
