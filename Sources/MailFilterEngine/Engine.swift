import AppKit
import Foundation
import MailFilterCore
import Observation
import ServiceManagement

public struct DailyFilterStat: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let count: Int
    public let isToday: Bool
}

public struct DailyAccuracyStat: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let percent: Int
    public let totalAI: Int
}

public struct AccountStat: Identifiable, Sendable, Equatable {
    public let id: String
    public let tag: String
    public let count: Int
}

public enum SenderBehaviorMode: String, CaseIterable, Sendable {
    case smartNote
    case alwaysKeep
    case alwaysFilter
}

@MainActor
@Observable
public final class Engine {
    public static let shared = Engine()

    public var dryRun: Bool = true
    public var paused: Bool = false
    public var isScanning: Bool = false
    public private(set) var isMovingQueued: Bool = false
    public var lastScanDate: Date?
    public var statusLine: String = "Ready"
    public var aiAvailable: Bool = false
    public var aiStatusLabel: String = "Checking AI…"

    public var pollIntervalSeconds: Int = 60
    public var protectRepliedThreads: Bool = true
    public var ollamaFallbackEnabled: Bool = false
    public var ollamaModel: String = "llama3.2"
    public var maxMessagesPerAccount: Int = 25
    public var maxAgeHours: Int = 72
    public var includeMessageBody: Bool = false

    public var accounts: [AccountConfig] = [] {
        didSet { persistSettingsIfReady() }
    }
    public var rules: [FilterRule] = FilterRule.defaults {
        didSet { persistSettingsIfReady() }
    }
    public var alwaysAllow: [String] = [] {
        didSet { persistSettingsIfReady() }
    }
    public var alwaysFilterSenders: [String] = [] {
        didSet { persistSettingsIfReady() }
    }
    public var nuancedDomains: [String] = [] {
        didSet { persistSettingsIfReady() }
    }
    public var trainedExamples: [TrainedExample] = [] {
        didSet {
            recomputeCounts()
            persistSettingsIfReady()
        }
    }
    public var senderNotes: [SenderNote] = [] {
        didSet {
            recomputeCounts()
            persistSettingsIfReady()
        }
    }
    public var decisions: [FilterDecision] = [] {
        didSet { recomputeCounts() }
    }
    /// 1.5.15 Junk check: wanted mail found in the server's Junk folder (nothing moves until Rescue).
    public private(set) var junkFindings: [FilterDecision] = []
    /// 1.5.15 Junk check: junk-looking Junk emails left alone in the last check.
    public private(set) var junkLeftAloneCount: Int = 0
    /// 1.5.15 Junk check: earliest window start used in the last check (for the banner).
    public private(set) var junkCheckedSince: Date?
    private var junkLastCheck: [String: Date] = [:]
    /// 1.5.21 J2b: per account id, the receiving server's authserv-ids (learned from Inbox mail, once a day).
    private var authservIDs: [String: [String]] = [:]
    private var authservLearnedAt: [String: Date] = [:]
    private var authservFailedAt: [String: Date] = [:]
    /// 1.5.24: automatic scans check Junk at most once an hour (Scan Now always checks).
    private var lastJunkCheckRun: Date?
    private var checkedJunkOrder: [String] = []
    private var checkedJunkIDs: Set<String> = []

    public private(set) var todayFilteredDecisions: [FilterDecision] = []
    public private(set) var todayTotalCount: Int = 0
    public private(set) var todayFilteredByAccount: [AccountStat] = []
    public private(set) var weekFilteredTotal: Int = 0
    public private(set) var weekDailyStats: [DailyFilterStat] = []
    public private(set) var wouldMoveCount: Int = 0
    public private(set) var pendingFlaggedCount: Int = 0
    public private(set) var pendingTargetFoldersSummary: String = "Junk"
    public private(set) var knownSendersCount: Int = 0

    public private(set) var ruleDecisionCount: Int = 0
    public private(set) var aiDecisionCount: Int = 0
    public private(set) var aiNoteDecisionCount: Int = 0
    public private(set) var aiAgreementPercent: Int = 100
    public private(set) var aiTotalEvaluated: Int = 0
    public private(set) var aiOverrideCount: Int = 0
    public private(set) var avgAILatencyMs: Int = 0
    public private(set) var aiDailyAgreementTrend: [DailyAccuracyStat] = []

    public private(set) var activeAlert: AppAlert?
    public var dismissedAlertID: String?
    public var visibleAlert: AppAlert? {
        guard let activeAlert, dismissedAlertID != activeAlert.id else { return nil }
        return activeAlert
    }

    public var lastMailKitTriggerDate: Date?
    public var mailKitTriggerCount: Int = 0
    private var lastAgeSweepDate: Date?
    public var onKeptNotification: ((FilterDecision) -> Void)?
    public var excludedContactEmails: [String] = []
    public var subscriptions: [SubscriptionRecord] = []
    public var activeSubscriptionsCount: Int {
        subscriptions.filter { $0.status == .active || $0.status == .returnedAfterFirstTry }.count
    }
    public var launchAtLogin: Bool = false
    public var launchAtLoginNeedsApproval: Bool = false
    public var launchAtLoginStatusText: String = ""

    private let store: FilterStore
    private static let configWriteQueue = DispatchQueue(label: "io.github.kfattic.mailfilter.config", qos: .utility)
    private let mailBridge: any MailBridging
    private let classifier: any Classifying
    private let dropBoxDirectory: URL?
    private var configContainerDirectory: URL? {
        dropBoxDirectory?.deletingLastPathComponent()
    }
    private let knownSenders = KnownSenders()
    private var cachedKnownSenders: Set<String> = []
    private var lastKnownSendersRefresh: Date?
    private var seenMessageIDs: Set<String> = []
    private var seenOrder: [String] = []
    private var inFlightMessageIDs: Set<String> = []
    private var bodyAttempts: [String: Int] = [:]
    private var timerTask: Task<Void, Never>?
    private var queueRetryTask: Task<Void, Never>?
    private var queuedFlushTask: Task<Void, Never>?
    private var persistTask: Task<Void, Never>?
    private var backoffUntilByAccount: [String: Date] = [:]
    private var mailKitObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var wakeCatchUpTask: Task<Void, Never>?
    private var lastActiveAt: Date?
    private var lastExtensionConfigData: Data?
    private var isBootstrapped = false

    public init(
        store: FilterStore = FilterStore(),
        mailBridge: any MailBridging = MailBridge(),
        classifier: any Classifying = AIClassifier(),
        dropBoxDirectory: URL? = nil
    ) {
        self.store = store
        self.mailBridge = mailBridge
        self.classifier = classifier
        self.dropBoxDirectory = dropBoxDirectory
    }

    public func start() {
        guard !isBootstrapped else { return }
        let state = store.load()
        let hadLegacyErrors = state.decisions.contains { $0.status == .error }
        applyLoadedState(state)
        let launchLastActive = lastActiveAt
        isBootstrapped = true
        MailKitDropBox.writeHeartbeat(to: configContainerDirectory)
        syncExtensionConfig()
        if hadLegacyErrors {
            persistState()
        }
        refreshAIAvailability()
        refreshLaunchAtLoginStatus()
        startPollingLoop()
        startQueueRetryLoop()
        startMailKitListener()
        startWakeObserver()
        Task {
            await drainMailKitDropBox()
        }
        if !autoRetryCandidates().isEmpty {
            scheduleQueuedMoveFlush(delaySeconds: 3)
        }
        if !paused,
           InboxCatchUp.parameters(
               lastActive: launchLastActive,
               maxAgeHours: maxAgeHours,
               maxMessagesPerAccount: maxMessagesPerAccount,
               manual: false,
               forceCatchUp: true
           ).isCatchUp {
            scheduleCatchUpScan(gapReference: launchLastActive, delaySeconds: 10)
        }
    }

    /// Tests only: load a persisted state without starting polling/listeners.
    public func applyLoadedStateForTesting(_ state: PersistedState) {
        applyLoadedState(state)
    }

    public func setAuthservIDsForTesting(_ ids: [String: [String]]) {
        authservIDs = ids
        for key in ids.keys { authservLearnedAt[key] = Date() }
    }

    public func flushStateSync() {
        persistTask?.cancel()
        persistTask = nil
        let state = PersistedState(
            settings: currentSettings(),
            decisions: decisions,
            seenMessageIDs: seenOrder,
            lastScanDate: lastScanDate,
            // 1.5.19: was missing since 1.5.15, so quitting wiped the Junk-check state.
            junkFindings: junkFindings,
            junkLastCheck: junkLastCheck,
            checkedJunkIDs: checkedJunkOrder,
            authservIDs: authservIDs
        )
        store.saveSync(state)
        syncExtensionConfig()
        // Claude S2 rest (1.5.13): wait for pending config.json writes before the app quits.
        Self.configWriteQueue.sync {}
    }

    public func clearExtensionHeartbeat() {
        MailKitDropBox.clearHeartbeat(in: configContainerDirectory)
    }

    public func refreshKnownSenders(requestContactsPrompt: Bool) async {
        if requestContactsPrompt {
            _ = await KnownSenders.requestContactsAccessIfNeeded()
        }
        // Contacts-only (instant, 0 AppleEvents to Mail.app so Mail is never blocked or relaunched).
        let excludedSet = Set(excludedContactEmails.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        await knownSenders.rebuild(sentRecipients: [], excludedEmails: excludedSet)
        cachedKnownSenders = await knownSenders.snapshot()
        knownSendersCount = cachedKnownSenders.count
        lastKnownSendersRefresh = Date()
        syncExtensionConfig()
        store.appendLog("ALLOW rebuilt known contacts count=\(knownSendersCount) excluded=\(excludedSet.count)")
    }

    public func setExcludedContactEmails(_ emails: [String]) async {
        let normalized = Array(Set(
            emails.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && $0.contains("@") }
        )).sorted()
        excludedContactEmails = normalized
        persistState()
        await refreshKnownSenders(requestContactsPrompt: false)
    }

    public func auditContactsWithAI(onProgress: @escaping @MainActor (Int, Int) -> Void) async -> [ContactAuditResult] {
        let ok = await KnownSenders.requestContactsAccessIfNeeded()
        guard ok else { return [] }
        let entries = KnownSenders.contactEntries()
        // 1.5.18: no Sent-mailbox lookup here — reading 500 sent messages one Apple event at a time
        // kept Mail at 100% CPU for minutes and blocked the audit (and scans) behind it.
        return await ContactAuditor.audit(entries: entries) { done, total in
            Task { @MainActor in
                onProgress(done, total)
            }
        }
    }

    public func clearPendingQueue() {
        var cleared = 0
        for idx in decisions.indices where (decisions[idx].status == .wouldMove || decisions[idx].status == .error) && decisions[idx].notFoundInInbox != true {
            decisions[idx].notFoundInInbox = true
            decisions[idx].autoMoveAttempts = 5
            decisions[idx].reason = "Removed from queue"
            cleared += 1
        }
        if cleared > 0 {
            persistState()
            clearAlert()
            statusLine = "Cleared \(cleared) queued item(s)"
            store.appendLog("QUEUE cleared count=\(cleared)")
        }
    }

    public func dismissActiveAlert() {
        dismissedAlertID = activeAlert?.id
        updateDockBadge()
    }

    public func retryActiveAlert() async {
        clearAlert()
        if !autoRetryCandidates().isEmpty {
            await processPendingMoves(manual: false)
        } else {
            await scanNow(manual: true)
        }
        if !pendingRestoreCandidates().isEmpty {
            await processPendingRestores()
        }
    }

    public func openMailApp() {
        let url = URL(fileURLWithPath: "/System/Applications/Mail.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        clearAlert(idPrefix: "mail-not-running")
    }

    private func setAlert(_ alert: AppAlert) {
        if let existing = activeAlert, existing.id == alert.id {
            var updated = alert
            updated.firstSeenAt = existing.firstSeenAt
            activeAlert = updated
        } else {
            activeAlert = alert
            dismissedAlertID = nil
        }
        updateDockBadge()
    }

    private func clearAlert(idPrefix: String? = nil) {
        if let idPrefix {
            guard activeAlert?.id.hasPrefix(idPrefix) == true else { return }
        }
        activeAlert = nil
        dismissedAlertID = nil
        updateDockBadge()
    }

    private func updateDockBadge() {
        guard NSApp != nil else { return }
        guard let alert = visibleAlert else {
            NSApp.dockTile.badgeLabel = nil
            return
        }
        switch alert.severity {
        case .critical:
            NSApp.dockTile.badgeLabel = "!"
        case .warning:
            NSApp.dockTile.badgeLabel = Date().timeIntervalSince(alert.firstSeenAt) >= 120 ? "!" : nil
        }
    }

    public func refreshLaunchAtLoginStatus() {
        switch SMAppService.mainApp.status {
        case .enabled:
            launchAtLogin = true
            launchAtLoginNeedsApproval = false
            launchAtLoginStatusText = "Active in System Settings → Login Items"
        case .requiresApproval:
            launchAtLogin = true
            launchAtLoginNeedsApproval = true
            launchAtLoginStatusText = "Needs approval in System Settings → Login Items"
        case .notRegistered, .notFound:
            launchAtLogin = false
            launchAtLoginNeedsApproval = false
            launchAtLoginStatusText = "Off"
        @unknown default:
            launchAtLogin = false
            launchAtLoginNeedsApproval = false
            launchAtLoginStatusText = "Off"
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            store.appendLog("LOGIN Launch at login \(enabled ? "enabled" : "disabled")")
        } catch {
            store.appendLog("WARN  login item: \(error.localizedDescription)")
        }
        refreshLaunchAtLoginStatus()
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func applyLoadedState(_ state: PersistedState) {
        dryRun = state.settings.dryRun
        paused = state.settings.paused
        pollIntervalSeconds = state.settings.pollIntervalSeconds
        protectRepliedThreads = state.settings.protectRepliedThreads
        ollamaFallbackEnabled = state.settings.ollamaFallbackEnabled
        ollamaModel = state.settings.ollamaModel
        maxMessagesPerAccount = state.settings.maxMessagesPerAccount
        maxAgeHours = state.settings.maxAgeHours
        includeMessageBody = state.settings.includeMessageBody
        accounts = state.settings.accounts
        rules = state.settings.rules.isEmpty ? FilterRule.defaults : state.settings.rules
        alwaysAllow = state.settings.alwaysAllow
        alwaysFilterSenders = state.settings.alwaysFilterSenders
        nuancedDomains = state.settings.nuancedDomains
        trainedExamples = state.settings.trainedExamples
        senderNotes = state.settings.senderNotes.map { note in
            // Claude R1: one-time migration of pre-1.5.11 notes to the explicit "Filter after" value.
            guard note.retentionDays == nil else { return note }
            var migrated = note
            migrated.retentionDays = PromptBuilder.migratedRetentionDays(forNoteText: note.note)
            return migrated
        }
        excludedContactEmails = state.settings.excludedContactEmails
        subscriptions = state.settings.subscriptions
        decisions = Array(state.decisions.prefix(2000)).map { item in
            guard item.status == .error else { return item }
            var copy = item
            copy.status = .wouldMove
            copy.reason = "Flagged to move (move manually or clear)"
            return copy
        }
        seenOrder = state.seenMessageIDs
        seenMessageIDs = Set(state.seenMessageIDs)
        lastScanDate = state.lastScanDate
        let newestDecisionDate = decisions.map(\.processedAt).max()
        if let s = state.lastScanDate, let d = newestDecisionDate {
            lastActiveAt = max(s, d)
        } else {
            lastActiveAt = state.lastScanDate ?? newestDecisionDate
        }
        junkFindings = state.junkFindings ?? []
        junkLastCheck = state.junkLastCheck ?? [:]
        checkedJunkOrder = state.checkedJunkIDs ?? []
        authservIDs = state.authservIDs ?? [:]
        checkedJunkIDs = Set(checkedJunkOrder)
        recomputeCounts()
    }

    public func refreshAIAvailability() {
        let info = AIClassifier.availabilitySummary()
        aiAvailable = info.available
        aiStatusLabel = info.label
    }

    public func setDryRun(_ value: Bool) {
        guard dryRun != value else { return }
        dryRun = value
        persistState()
        store.appendLog("MODE  \(value ? "Dry Run ON" : "Auto-Move ON")")
    }

    public func togglePaused() {
        paused.toggle()
        persistState()
        statusLine = paused ? "Paused" : "Ready"
        store.appendLog("STATE \(paused ? "Paused" : "Resumed")")
    }

    public func setPollInterval(_ seconds: Int) {
        guard pollIntervalSeconds != seconds else { return }
        pollIntervalSeconds = seconds
        persistState()
        startPollingLoop()
    }

    public func setMaxAgeHours(_ hours: Int) {
        guard maxAgeHours != hours else { return }
        maxAgeHours = hours
        persistState()
    }

    public func setMaxMessagesPerAccount(_ count: Int) {
        guard maxMessagesPerAccount != count else { return }
        maxMessagesPerAccount = count
        persistState()
    }

    public func setIncludeMessageBody(_ value: Bool) {
        guard includeMessageBody != value else { return }
        includeMessageBody = value
        persistState()
    }

    public func setProtectRepliedThreads(_ value: Bool) {
        protectRepliedThreads = value
        persistState()
    }

    public func setOllamaFallback(_ enabled: Bool) {
        ollamaFallbackEnabled = enabled
        persistState()
    }

    public func openLogFile() {
        try? store.ensureDirectory()
        if !FileManager.default.fileExists(atPath: store.logURL.path) {
            store.appendLog("LOG   opened")
        }
        NSWorkspace.shared.open(store.logURL)
    }

    public func refreshAccountsFromMail() async {
        let run = RunLog("discoverAccounts", store: store)
        var outcome = "stopped early"
        defer { run.finish(outcome) }

        guard mailBridge.isMailRunning() else {
            statusLine = "Open Mail.app to detect accounts"
            outcome = "Mail.app not running"
            setAlert(AppAlert.friendly(accountTag: nil, rawError: "Mail.app is not running"))
            return
        }
        statusLine = "Loading Mail accounts…"
        do {
            let discovered = try await mailBridge.discoverAccounts()
            mergeDiscoveredAccounts(discovered)
            persistState()
            clearAlert()
            statusLine = "Found \(accounts.count) Mail account(s)"
            outcome = "found \(accounts.count)"
        } catch {
            let msg = error.localizedDescription
            statusLine = "Mail error: \(msg)"
            outcome = "error: \(msg)"
            setAlert(AppAlert.friendly(accountTag: nil, rawError: msg))
            store.appendLog("ERROR discoverAccounts: \(msg)")
        }
    }

    public func rescanRecent() async {
        let userDecidedIDs = Set(decisions.filter(\.isUserOverridden).map(\.messageID))
        seenMessageIDs = userDecidedIDs
        seenOrder = Array(userDecidedIDs)
        backoffUntilByAccount.removeAll()
        bodyAttempts.removeAll()
        await scanNow(manual: true)
    }

    public func catchUpMissedMail(days: Int = 7) async {
        let since = Date().addingTimeInterval(-Double(max(1, days)) * 86_400)
        await scanNow(manual: true, catchUpSince: since)
    }

    public func scanNow(manual: Bool = true, catchUpSince: Date? = nil) async {
        guard !isScanning else { return }
        if manual {
            backoffUntilByAccount.removeAll()
        } else if let until = backoffUntilByAccount["__discover__"], Date() < until {
            return
        }

        let run = RunLog("scan \(manual ? "manual" : "auto")", store: store)
        var outcome = "stopped early"
        defer { run.finish(outcome) }

        refreshAIAvailability()
        guard mailBridge.isMailRunning() else {
            statusLine = "Waiting for Mail.app"
            outcome = "Mail.app not running"
            if manual {
                setAlert(AppAlert.friendly(accountTag: nil, rawError: "Mail.app is not running"))
            }
            return
        }
        guard aiAvailable || ollamaFallbackEnabled else {
            statusLine = "Waiting for Apple Intelligence (\(aiStatusLabel))"
            outcome = "AI unavailable: \(aiStatusLabel)"
            return
        }

        isScanning = true
        statusLine = "Checking Mail.app…"
        defer { isScanning = false }

        if accounts.isEmpty {
            do {
                let discovered = try await mailBridge.discoverAccounts()
                mergeDiscoveredAccounts(discovered)
                backoffUntilByAccount["__discover__"] = nil
                clearAlert(idPrefix: "error-")
                clearAlert(idPrefix: "timeout-")
            } catch {
                let msg = error.localizedDescription
                statusLine = "Mail busy: \(msg)"
                outcome = "account discovery failed"
                setAlert(AppAlert.friendly(accountTag: nil, rawError: msg))
                store.appendLog("ERROR discoverAccounts: \(msg)")
                backoffUntilByAccount["__discover__"] = Date().addingTimeInterval(900)
                return
            }
        }

        let settingsSnapshot = currentSettings()
        let scanParams = InboxCatchUp.parameters(
            lastActive: catchUpSince ?? lastActiveAt,
            maxAgeHours: settingsSnapshot.maxAgeHours,
            maxMessagesPerAccount: settingsSnapshot.maxMessagesPerAccount,
            manual: manual,
            forceCatchUp: catchUpSince != nil
        )
        if scanParams.isCatchUp {
            store.appendLog("CATCHUP scanning up to \(scanParams.fetchLimit) msgs / \(scanParams.maxAgeHours)h per account")
        }
        var newlyScored = 0
        var movedOrWouldMove = 0
        var hadAccountError = false
        var lastErrorLine = ""

        for account in settingsSnapshot.accounts where account.enabled {
            if !manual, let until = backoffUntilByAccount[account.id], Date() < until {
                continue
            }

            statusLine = scanParams.isCatchUp ? "Catching up \(account.shortTag)…" : "Reading \(account.shortTag) headers…"
            let fetchLimit = scanParams.fetchLimit
            let skipIDs = Array(seenOrder.suffix(50))

            do {
                let headers = try await mailBridge.fetchRecentInboxHeaders(
                    accountName: account.id,
                    maxCount: fetchLimit,
                    maxAgeHours: scanParams.maxAgeHours,
                    skipIDs: skipIDs
                )
                backoffUntilByAccount[account.id] = nil
                clearAlert(idPrefix: "timeout-\(account.shortTag)")
                clearAlert(idPrefix: "error-\(account.shortTag)")
                clearAlert(idPrefix: "mail-not-running")
                let unseen = headers.filter { !seenMessageIDs.contains($0.messageID) }
                var toMoveIDs: [String] = []

                // Claude #16 + #14: prewarm the model once, and read every needed body in one AppleScript.
                let aiCandidates = unseen.filter {
                    PromptBuilder.shouldBypass(message: $0, settings: settingsSnapshot) == nil &&
                        PromptBuilder.shouldAutoFilter(message: $0, settings: settingsSnapshot) == nil
                }
                if !aiCandidates.isEmpty && aiAvailable {
                    classifier.prewarm(settings: settingsSnapshot)
                }
                let needBodyIDs = aiCandidates
                    .filter { $0.snippet.isEmpty && (settingsSnapshot.includeMessageBody || PromptBuilder.isNuancedSender($0.senderEmail, settings: settingsSnapshot)) }
                    .map(\.messageID)
                var batchSnippets: [String: String] = [:]
                if needBodyIDs.count > 1 {
                    statusLine = "Reading \(needBodyIDs.count) bodies (\(account.shortTag))…"
                    batchSnippets = (try? await mailBridge.fetchMessageSnippets(messageIDs: needBodyIDs, accountName: account.id)) ?? [:]
                }

                for (index, var msg) in unseen.enumerated() {
                    guard claim(msg.messageID) else { continue }
                    defer { release(msg.messageID) }

                    statusLine = "Scoring \(index + 1)/\(unseen.count) (\(account.shortTag))…"
                    if msg.snippet.isEmpty, let pre = batchSnippets[msg.messageID], !pre.isEmpty {
                        msg.snippet = pre
                    }
                    guard let snippet = await snippetIfNeeded(for: msg, account: account, settings: settingsSnapshot) else {
                        if (bodyAttempts[msg.messageID] ?? 0) >= 3 {
                            let fallbackDecision = FilterDecision(
                                messageID: msg.messageID,
                                accountName: account.id,
                                accountTag: account.shortTag,
                                senderName: msg.senderName,
                                senderEmail: msg.senderEmail,
                                subject: msg.subject,
                                receivedAt: msg.receivedAt,
                                status: .kept,
                                matchedRule: nil,
                                reason: "Kept: body unavailable for nuanced sender",
                                confidence: 100,
                                destinationFolder: account.destinationFolder,
                                engineUsed: "Rule Bypass",
                                latencyMs: 0,
                                decisionNote: "Kept safely after 3 attempts to read body",
                                usedNuancedContext: PromptBuilder.isNuancedSender(msg.senderEmail, settings: settingsSnapshot)
                            )
                            upsertDecision(fallbackDecision)
                            markSeen(msg.messageID)
                            bodyAttempts[msg.messageID] = nil
                            newlyScored += 1
                            schedulePersistState()
                        }
                        continue
                    }
                    msg.snippet = snippet

                    guard let decision = await classifyOnly(message: msg, account: account, settings: settingsSnapshot) else {
                        continue
                    }
                    upsertDecision(decision)
                    markSeen(msg.messageID)
                    newlyScored += 1
                    if decision.status == .wouldMove {
                        toMoveIDs.append(decision.messageID)
                        if settingsSnapshot.dryRun {
                            movedOrWouldMove += 1
                        }
                    }
                    schedulePersistState()
                }

                if !settingsSnapshot.dryRun && !toMoveIDs.isEmpty {
                    isMovingQueued = true
                    defer { isMovingQueued = false }
                    let scanWindow = max(60, scanParams.fetchLimit + 20)
                    let outcome = await moveInBatches(
                        ids: toMoveIDs, accountName: account.id, destination: account.destinationFolder,
                        scanWindow: scanWindow, timeoutSeconds: 25,
                        status: { remaining, _ in "Moving \(remaining) filtered (\(account.shortTag))…" },
                        onBatch: { moved, _ in "MOVED [\(account.shortTag)] batch count=\(moved) -> \(account.destinationFolder)" }
                    )
                    movedOrWouldMove += outcome.moved
                    if let error = outcome.error {
                        hadAccountError = true
                        lastErrorLine = "\(account.shortTag) move queued: \(error.localizedDescription)"
                        markRemainingForAutoRetry(ids: outcome.remaining, accountName: account.id)
                        setAlert(AppAlert.friendly(accountTag: account.shortTag, rawError: error.localizedDescription))
                        store.appendLog("WARN  move defer [\(account.shortTag)]: \(error.localizedDescription)")
                        backoffUntilByAccount[account.id] = Date().addingTimeInterval(300)
                    }
                }
            } catch {
                hadAccountError = true
                lastErrorLine = "\(account.shortTag) busy: \(error.localizedDescription)"
                setAlert(AppAlert.friendly(accountTag: account.shortTag, rawError: error.localizedDescription))
                store.appendLog("ERROR scan \(account.shortTag): \(error.localizedDescription)")
                backoffUntilByAccount[account.id] = Date().addingTimeInterval(600)
            }
        }

        if !hadAccountError {
            let now = Date()
            lastScanDate = now
            lastActiveAt = now
        }
        if manual || lastJunkCheckRun.map({ Date().timeIntervalSince($0) >= JunkCheck.autoIntervalSeconds }) ?? true {
            lastJunkCheckRun = Date()
            await checkJunkFolders(settings: settingsSnapshot)
        }
        await sweepAgedSmartNoteDecisions()
        persistState()

        if hadAccountError && newlyScored == 0 {
            statusLine = lastErrorLine
        } else if newlyScored == 0 {
            statusLine = decisions.isEmpty ? "No recent Inbox messages" : "Up to date (0 new)"
        } else if dryRun {
            statusLine = "Checked \(newlyScored) · \(movedOrWouldMove) would move"
        } else {
            statusLine = "Checked \(newlyScored) · \(movedOrWouldMove) moved"
        }

        outcome = "checked \(newlyScored), \(movedOrWouldMove) \(dryRun ? "would move" : "moved")\(hadAccountError ? ", with account errors" : "")"
    }

    // MARK: - 1.5.15 Junk check

    /// Reads each account's server Junk folder since the last check (minus 1 day, max 30 days) and runs the
    /// same rules + AI as the Inbox. Wanted mail is listed in `junkFindings`; nothing is moved or deleted.
    /// 1.5.21 J2b: learn which authserv-id(s) this account's own server stamps, from up to 12 recent Inbox messages.
    /// Only lines with that id count as "sender verified" (Junk check and the J1 server-Junk rescue).
    func learnAuthservIDsIfNeeded(accountID: String, tag: String) async {
        if let at = authservLearnedAt[accountID], Date().timeIntervalSince(at) < 86_400 { return }
        // 1.5.24 (review): a failed try (Mail busy, fetch error) retries after 1 h, not 24 h.
        if let failed = authservFailedAt[accountID], Date().timeIntervalSince(failed) < 3600 { return }
        let inbox: [IncomingMessage]
        let got: [String: String]
        do {
            inbox = try await mailBridge.fetchRecentHeaders(accountName: accountID, mailboxName: "INBOX", maxCount: 12, since: Date().addingTimeInterval(-30 * 86_400))
            got = inbox.isEmpty ? [:] : try await mailBridge.fetchAuthenticationResults(messageIDs: inbox.map(\.messageID), accountName: accountID, mailboxName: "INBOX")
        } catch {
            authservFailedAt[accountID] = Date()
            store.appendLog("AUTH  [\(tag)] couldn't read Inbox headers (\(error.localizedDescription)); retry in 1 hour")
            return
        }
        authservLearnedAt[accountID] = Date()
        authservFailedAt[accountID] = nil
        let ids = inbox.map(\.messageID)
        let samples = ids.map { got[$0]?.components(separatedBy: "\n").filter { !$0.isEmpty } ?? [] }
        let learned = MailKitIncomingEvent.learnAuthservIDs(samples: samples)
        guard !learned.isEmpty else {
            // 1.5.24 (review): a full sample with no consistent stamp means the server stopped stamping
            // (or the account moved): forget the old id so a forged line with it can't verify.
            if ids.count >= 8, authservIDs[accountID] != nil {
                authservIDs[accountID] = nil
                schedulePersistState()
                store.appendLog("AUTH  [\(tag)] mail-server stamp no longer found; forgot the old one, senders stay unverified")
            } else if ids.count < 8 {
                store.appendLog("AUTH  [\(tag)] only \(ids.count) Inbox messages in 30 days (need 8); senders stay unverified")
            } else {
                store.appendLog("AUTH  [\(tag)] no consistent mail-server stamp in \(ids.count) Inbox messages; senders stay unverified")
            }
            return
        }
        if learned != authservIDs[accountID] {
            authservIDs[accountID] = learned
            store.appendLog("AUTH  [\(tag)] trusted mail server: \(learned.joined(separator: ", "))")
            schedulePersistState()
        }
    }

    func checkJunkFolders(settings: FilterSettings) async {
        let now = Date()
        var earliest: Date?
        var leftAlone = 0
        for account in settings.accounts where account.enabled {
            guard let junk = JunkCheck.junkFolder(for: account) else { continue }
            await learnAuthservIDsIfNeeded(accountID: account.id, tag: account.shortTag)
            let since = JunkCheck.windowStart(lastCheck: junkLastCheck[account.id], now: now)
            earliest = min(earliest ?? since, since)
            statusLine = "Checking \(account.shortTag) \(junk)…"
            let headers: [IncomingMessage]
            do {
                headers = try await mailBridge.fetchRecentHeaders(accountName: account.id, mailboxName: junk, maxCount: 200, since: since)
            } catch {
                store.appendLog("WARN  junk check [\(account.shortTag)]: \(error.localizedDescription)")
                continue
            }
            let filedByUs = Set(decisions.filter { $0.accountName == account.id && $0.status == .moved }.map(\.messageID))
            let listed = Set(junkFindings.map(\.messageID))
            let pending = headers.filter {
                !checkedJunkIDs.contains($0.messageID) && !filedByUs.contains($0.messageID) && !listed.contains($0.messageID)
            }
            let batch = Array(pending.prefix(JunkCheck.perScanLimit))
            let needBody = batch.filter {
                PromptBuilder.shouldBypass(message: $0, settings: settings) == nil &&
                    PromptBuilder.shouldAutoFilter(message: $0, settings: settings) == nil
            }.map(\.messageID)
            if !needBody.isEmpty && aiAvailable {
                classifier.prewarm(settings: settings)
            }
            var bodies: [String: String] = [:]
            var chunkStart = 0
            while chunkStart < needBody.count {
                let chunk = Array(needBody[chunkStart..<min(chunkStart + 25, needBody.count)])
                let got = (try? await mailBridge.fetchMessageSnippets(messageIDs: chunk, accountName: account.id, mailboxName: junk)) ?? [:]
                bodies.merge(got) { a, _ in a }
                chunkStart += 25
            }
            var found = 0
            var rescued = 0
            var allDone = batch.count == pending.count
            // 1.5.20: a full page of headers may hide older unchecked mail; don't advance past it.
            if headers.count >= 200 { allDone = false }
            var needsAuth: [(IncomingMessage, ClassificationResult)] = []
            var trustedCandidates: [(IncomingMessage, ClassificationResult)] = []
            func addFinding(_ msg: IncomingMessage, _ result: ClassificationResult, note: String) {
                found += 1
                let finding = FilterDecision(
                    messageID: msg.messageID,
                    accountName: account.id,
                    accountTag: account.shortTag,
                    senderName: msg.senderName,
                    senderEmail: msg.senderEmail,
                    subject: msg.subject,
                    receivedAt: msg.receivedAt,
                    status: .kept,
                    matchedRule: result.matchedRule,
                    reason: result.reason,
                    confidence: result.confidence,
                    destinationFolder: junk,
                    engineUsed: result.engineUsed,
                    latencyMs: result.latencyMs,
                    decisionNote: note,
                    usedNuancedContext: PromptBuilder.isNuancedSender(msg.senderEmail, settings: settings)
                )
                junkFindings.insert(finding, at: 0)
                // 1.5.20: log each one so a lost list can be rebuilt from actions.log.
                store.appendLog("JUNK  [\(account.shortTag)] FOUND \(finding.logRef) \(msg.senderEmail) | \(msg.subject) (\(result.reason) · \(result.confidence)%)")
            }
            for (index, var msg) in batch.enumerated() {
                statusLine = "Checking \(junk) \(index + 1)/\(batch.count) (\(account.shortTag))…"
                if let body = bodies[msg.messageID] { msg.snippet = body }
                let result: ClassificationResult
                do {
                    result = try await classifier.classify(message: msg, settings: settings)
                } catch {
                    allDone = false
                    continue
                }
                markJunkChecked(msg.messageID)
                // 1.5.23: trusted senders are decided after the sender check below.
                if PromptBuilder.isTrustedJunkSender(msg.senderEmail, settings: settings) {
                    trustedCandidates.append((msg, result))
                    continue
                }
                switch JunkCheck.verdict(for: result) {
                case .leave:
                    leftAlone += 1
                    logJunkLeft(account.shortTag, msg, result)
                case .needsAuth:
                    needsAuth.append((msg, result))
                case .wanted:
                    addFinding(msg, result, note: "Found in \(junk)")
                }
            }
            // 1.5.20 J2: From-address / subject rules only count for senders the server verified
            // (spoofed "Always Allow" or contact mail is exactly what lands in Junk).
            if !needsAuth.isEmpty || !trustedCandidates.isEmpty {
                let ids = (needsAuth + trustedCandidates).map(\.0.messageID)
                var auth: [String: String] = [:]
                var start = 0
                while start < ids.count {
                    let chunk = Array(ids[start..<min(start + 25, ids.count)])
                    let got = (try? await mailBridge.fetchAuthenticationResults(messageIDs: chunk, accountName: account.id, mailboxName: junk)) ?? [:]
                    auth.merge(got) { a, _ in a }
                    start += 25
                }
                let trustedIDs = Set(authservIDs[account.id] ?? [])
                func verified(_ msg: IncomingMessage) -> Bool {
                    let lines = auth[msg.messageID]?.components(separatedBy: "\n") ?? []
                    return MailKitIncomingEvent.isSenderAuthenticated(authResults: lines, senderRaw: msg.senderRaw, trustedAuthservIDs: trustedIDs)
                }
                // 1.5.23 (Kurt, 2026-12-06): verified mail from a trusted sender goes back to the Inbox (teaches the
                // server "not junk"), then gets the normal decision: kept, or filed to the account's folder.
                for (msg, result) in trustedCandidates {
                    if verified(msg) {
                        if dryRun || paused {
                            addFinding(msg, result, note: "Found in \(junk) · trusted sender verified (\(dryRun ? "dry run" : "paused"))")
                        } else if await autoRescueFromJunk(msg, result, account: account, junk: junk) {
                            rescued += 1
                        } else {
                            allDone = false
                        }
                        continue
                    }
                    switch JunkCheck.verdict(for: result) {
                    case .wanted:
                        addFinding(msg, result, note: "Found in \(junk)")
                    case .needsAuth, .leave:
                        leftAlone += 1
                        store.appendLog("JUNK  [\(account.shortTag)] left \(msg.senderEmail) | \(msg.subject) (\(result.reason); trusted sender not verified)")
                    }
                }
                for (msg, result) in needsAuth {
                    if verified(msg) {
                        addFinding(msg, result, note: "Found in \(junk) · sender verified")
                    } else {
                        leftAlone += 1
                        store.appendLog("JUNK  [\(account.shortTag)] not listed \(msg.senderEmail) | \(msg.subject) (\(result.reason); sender not verified\((self.authservIDs[account.id] ?? []).isEmpty ? " — mail server not learned yet" : ""))")
                    }
                }
            }
            if allDone { junkLastCheck[account.id] = now }
            if !batch.isEmpty {
                store.appendLog("JUNK  [\(account.shortTag)] checked \(batch.count) in \(junk) since \(ISO8601DateFormatter().string(from: since)) · wanted \(found)\(rescued > 0 ? " · moved back \(rescued)" : "")\(allDone ? "" : " · more next scan")")
            }
        }
        junkLeftAloneCount = leftAlone
        junkCheckedSince = earliest
        junkFindings.sort { $0.receivedAt > $1.receivedAt }
        schedulePersistState()
    }

    private func markJunkChecked(_ id: String) {
        guard checkedJunkIDs.insert(id).inserted else { return }
        checkedJunkOrder.append(id)
        if checkedJunkOrder.count > 3000 {
            let drop = checkedJunkOrder.count - 3000
            for old in checkedJunkOrder.prefix(drop) { checkedJunkIDs.remove(old) }
            checkedJunkOrder.removeFirst(drop)
        }
    }

    /// 18b (1.5.24): the one Inbox → folder batch-move loop (chunks of 25, mark moved, 300 ms pause).
    /// Stops on a short batch (marks the rest not found) or on an error (returned for the caller to handle).
    private func moveInBatches(ids: [String], accountName: String, destination: String, scanWindow: Int, timeoutSeconds: Int,
                               status: (Int, Int) -> String, onBatch: (Int, Int) -> String)
        async -> (moved: Int, remaining: [String], error: Error?) {
        var remaining = ids
        var total = 0
        while !remaining.isEmpty {
            statusLine = status(remaining.count, total)
            do {
                let expectedMax = min(remaining.count, 25)
                let moved = try await mailBridge.moveMessagesBatch(
                    messageIDs: remaining, accountName: accountName, fromMailbox: "INBOX", toMailbox: destination,
                    maxMoves: 25, scanWindow: scanWindow, timeoutSeconds: timeoutSeconds
                )
                let movedSet = Set(moved)
                for idx in decisions.indices where movedSet.contains(decisions[idx].messageID) && decisions[idx].status == .wouldMove {
                    decisions[idx].status = .moved
                    decisions[idx].autoMoveAttempts = nil
                    decisions[idx].autoMoveFirstTry = nil
                }
                remaining.removeAll { movedSet.contains($0) }
                total += moved.count
                let line = onBatch(moved.count, total)
                schedulePersistState()
                if !moved.isEmpty { store.appendLog(line) }
                if moved.count < expectedMax {
                    // The window was scanned once; the rest are no longer in recent Inbox (already moved).
                    if !remaining.isEmpty {
                        markNotFoundInInbox(ids: remaining, accountName: accountName, scanWindow: scanWindow)
                    }
                    break
                }
                if !remaining.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            } catch {
                return (total, remaining, error)
            }
        }
        return (total, remaining, nil)
    }

    /// 1.5.23: one line per Junk email left alone, so every verdict is in actions.log.
    private func logJunkLeft(_ tag: String, _ msg: IncomingMessage, _ result: ClassificationResult) {
        store.appendLog("JUNK  [\(tag)] left \(msg.senderEmail) | \(msg.subject) (\(result.reason) · \(result.confidence)%)")
    }

    /// 1.5.23: verified mail from a trusted sender (Always Allow / Smart Note) that the server put in Junk:
    /// move it to the Inbox, then apply the decision already made with the user's rules and notes.
    private func autoRescueFromJunk(_ msg: IncomingMessage, _ result: ClassificationResult, account: AccountConfig, junk: String) async -> Bool {
        guard !dryRun, !paused else { return false }
        let filter = result.shouldFilter
        if filter && account.destinationFolder.caseInsensitiveCompare(junk) == .orderedSame {
            logJunkLeft(account.shortTag, msg, result)   // its filter folder is Junk itself: nothing to do
            return true
        }
        do {
            try await mailBridge.moveMessage(messageID: msg.messageID, accountName: account.id, fromMailbox: junk,
                                             toMailbox: "INBOX", scanWindow: 1000, timeoutSeconds: 40)
        } catch {
            store.appendLog("WARN  auto-rescue [\(account.shortTag)] \(msg.senderEmail): \(error.localizedDescription)")
            return false
        }
        var decision = FilterDecision(
            messageID: msg.messageID,
            accountName: account.id,
            accountTag: account.shortTag,
            senderName: msg.senderName,
            senderEmail: msg.senderEmail,
            subject: msg.subject,
            receivedAt: msg.receivedAt,
            status: filter ? .wouldMove : .kept,
            matchedRule: result.matchedRule,
            reason: result.reason,
            confidence: result.confidence,
            destinationFolder: account.destinationFolder,
            engineUsed: result.engineUsed,
            latencyMs: result.latencyMs,
            decisionNote: "Moved back from \(junk) (trusted sender, verified)",
            usedNuancedContext: PromptBuilder.isNuancedSender(msg.senderEmail, settings: currentSettings())
        )
        if filter && !dryRun {
            decision.autoMoveAttempts = 1
            decision.autoMoveFirstTry = Date()
        }
        upsertDecision(decision)
        markSeen(msg.messageID)
        store.appendLog("JUNK  [\(account.shortTag)] MOVED BACK \(decision.logRef) \(msg.senderEmail) | \(msg.subject) -> INBOX (\(result.reason) · \(result.confidence)%)\(filter ? " · then to \(account.destinationFolder)" : "")")
        if filter { scheduleQueuedMoveFlush(delaySeconds: 1.5) }
        return true
    }

    /// Move a Junk finding to the Inbox (tells the server the sender is OK) and record it as a Keep.
    public func rescueFromJunk(_ finding: FilterDecision) async {
        guard junkFindings.contains(where: { $0.id == finding.id }) else { return }
        do {
            try await mailBridge.moveMessage(
                messageID: finding.messageID,
                accountName: finding.accountName,
                fromMailbox: finding.destinationFolder,
                toMailbox: "INBOX",
                scanWindow: 1000,   // 1.5.20: a 30-day Junk folder can hold more than 250
                timeoutSeconds: 40
            )
        } catch {
            store.appendLog("WARN  rescue [\(finding.accountTag)] \(finding.logRef): \(error.localizedDescription)")
            setAlert(AppAlert.friendly(accountTag: finding.accountTag, rawError: error.localizedDescription))
            return
        }
        junkFindings.removeAll { $0.id == finding.id }
        var kept = finding
        kept.status = .kept
        kept.userOverride = true
        kept.reason = "Rescued from \(finding.destinationFolder) by you"
        upsertDecision(kept)
        markSeen(finding.messageID)
        let senderKey = finding.senderEmail.isEmpty ? finding.senderName : finding.senderEmail
        trainedExamples.insert(TrainedExample(sender: senderKey, subject: finding.subject, verdict: .keep), at: 0)
        let clean = finding.senderEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !clean.isEmpty {
            alwaysFilterSenders.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        }
        store.appendLog("RESCUE [\(finding.accountTag)] \(finding.logRef) \(finding.destinationFolder) -> INBOX (by you)")
        statusLine = "Rescued 1 from \(finding.destinationFolder) (\(finding.accountTag))"
        persistState()
    }

    /// Leave a Junk finding where it is and record it as a Filter example.
    public func leaveInJunk(_ finding: FilterDecision) {
        guard junkFindings.contains(where: { $0.id == finding.id }) else { return }
        junkFindings.removeAll { $0.id == finding.id }
        let senderKey = finding.senderEmail.isEmpty ? finding.senderName : finding.senderEmail
        trainedExamples.insert(TrainedExample(sender: senderKey, subject: finding.subject, verdict: .filter), at: 0)
        store.appendLog("JUNK  [\(finding.accountTag)] \(finding.logRef) left in \(finding.destinationFolder) (by you)")
        persistState()
    }

    public func rescueAllFromJunk() async {
        for finding in junkFindings { await rescueFromJunk(finding) }
    }

    public func leaveAllInJunk() {
        for finding in junkFindings { leaveInJunk(finding) }
    }

    public func keepInInbox(_ decision: FilterDecision, alsoAllowSender: Bool = false) async {
        guard let idx = decisions.firstIndex(where: { $0.id == decision.id }) else { return }
        let run = RunLog("keep", store: store)
        var outcome = "stopped early"
        defer { run.finish(outcome) }

        var updated = decisions[idx]
        let wasMoved = (updated.status == .moved)

        updated.status = wasMoved ? .undone : .kept
        updated.userOverride = true
        updated.autoMoveAttempts = nil
        updated.autoMoveFirstTry = nil
        updated.notFoundInInbox = nil
        updated.reason = wasMoved ? "Restoring to Inbox…" : (alsoAllowSender ? "Kept & allowed by you" : "Kept by you")
        decisions[idx] = updated

        let senderKey = updated.senderEmail.isEmpty ? updated.senderName : updated.senderEmail
        trainedExamples.insert(
            TrainedExample(sender: senderKey, subject: updated.subject, verdict: .keep),
            at: 0
        )
        let cleanEmail = updated.senderEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !cleanEmail.isEmpty {
            alwaysFilterSenders.removeAll { $0.caseInsensitiveCompare(cleanEmail) == .orderedSame }
        }
        let hasNote = PromptBuilder.matchingSenderNote(for: updated.senderEmail, in: senderNotes) != nil
        if alsoAllowSender, !hasNote, !cleanEmail.isEmpty,
           !alwaysAllow.contains(where: { $0.caseInsensitiveCompare(cleanEmail) == .orderedSame }) {
            alwaysAllow.append(cleanEmail)
        }
        persistState()
        store.appendLog("KEEP  [\(updated.accountTag)] \(updated.logRef) allow=\(alsoAllowSender)")

        guard wasMoved else {
            outcome = "kept"
            return
        }
        do {
            try await mailBridge.moveMessage(
                messageID: updated.messageID,
                accountName: updated.accountName,
                fromMailbox: updated.destinationFolder,
                toMailbox: "INBOX",
                scanWindow: 250,
                timeoutSeconds: 30
            )
            if let liveIdx = decisions.firstIndex(where: { $0.id == decision.id }) {
                decisions[liveIdx].reason = "Restored to Inbox"
                decisions[liveIdx].restoreAttempts = nil
                decisions[liveIdx].restoreFirstTry = nil
            }
            persistState()
            clearAlert()
            statusLine = "Restored to Inbox"
            outcome = "restored"
        } catch {
            if let liveIdx = decisions.firstIndex(where: { $0.id == decision.id }) {
                decisions[liveIdx].reason = "Kept & allowed (restore retrying…)"
                decisions[liveIdx].restoreAttempts = 1
                decisions[liveIdx].restoreFirstTry = Date()
            }
            persistState()
            setAlert(AppAlert.friendly(accountTag: updated.accountTag, rawError: error.localizedDescription))
            statusLine = "Kept & allowed (restore retrying…)"
            store.appendLog("ERROR restore \(updated.logRef): \(error.localizedDescription)")
            outcome = "restore deferred"
        }
    }

    public func filterNow(_ decision: FilterDecision) async {
        guard let idx = decisions.firstIndex(where: { $0.id == decision.id }) else { return }
        var updated = decisions[idx]
        let senderKey = updated.senderEmail.isEmpty ? updated.senderName : updated.senderEmail
        trainedExamples.insert(
            TrainedExample(sender: senderKey, subject: updated.subject, verdict: .filter),
            at: 0
        )
        if !updated.senderEmail.isEmpty {
            alwaysAllow.removeAll { $0.caseInsensitiveCompare(updated.senderEmail) == .orderedSame }
        }

        updated.status = .wouldMove
        updated.userOverride = true
        updated.notFoundInInbox = nil
        updated.reason = "Queued to filter by you"
        if !dryRun {
            updated.autoMoveAttempts = 1
            updated.autoMoveFirstTry = Date()
        }
        decisions[idx] = updated
        persistState()
        store.appendLog("TRAIN [\(updated.accountTag)] \(updated.logRef) filter")
        scheduleQueuedMoveFlush(delaySeconds: 1.5)
    }

    public func saveSenderBehavior(decision: FilterDecision, mode: SenderBehaviorMode, noteText: String, retentionDays: Int? = nil) async {
        let cleanEmail = decision.senderEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = cleanEmail.isEmpty ? decision.senderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : cleanEmail
        guard !key.isEmpty else { return }

        let cleanedNote = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .smartNote:
            alwaysAllow.removeAll { $0.caseInsensitiveCompare(key) == .orderedSame }
            alwaysFilterSenders.removeAll { $0.caseInsensitiveCompare(key) == .orderedSame }
            if !cleanedNote.isEmpty {
                if let idx = senderNotes.firstIndex(where: { $0.sender.caseInsensitiveCompare(key) == .orderedSame }) {
                    senderNotes[idx].note = cleanedNote
                    senderNotes[idx].displayName = decision.senderName
                    senderNotes[idx].updatedAt = Date()
                    if let retentionDays { senderNotes[idx].retentionDays = max(0, retentionDays) }
                } else {
                    senderNotes.insert(
                        SenderNote(sender: key, displayName: decision.senderName, note: cleanedNote, retentionDays: max(0, retentionDays ?? 0)),
                        at: 0
                    )
                }
            }
            if let idx = decisions.firstIndex(where: { $0.id == decision.id }) {
                decisions[idx].engineUsed = "AI + Note"
                decisions[idx].usedNuancedContext = true
                decisions[idx].decisionNote = "Smart Note saved — AI inspects each email for this sender"
            }
            persistState()
            statusLine = "Saved Smart Note for \(decision.senderName)"
            store.appendLog("NOTE  [\(decision.accountTag)] \(decision.logRef) saved")
            if !cleanedNote.isEmpty {
                await reevaluateDecisionWithSmartNote(id: decision.id)
            }
        case .alwaysKeep:
            senderNotes.removeAll { $0.sender.caseInsensitiveCompare(key) == .orderedSame }
            alwaysFilterSenders.removeAll { $0.caseInsensitiveCompare(key) == .orderedSame }
            if !cleanEmail.isEmpty,
               !alwaysAllow.contains(where: { $0.caseInsensitiveCompare(cleanEmail) == .orderedSame }) {
                alwaysAllow.append(cleanEmail)
            }
            persistState()
            store.appendLog("RULE  [\(decision.accountTag)] \(key) set to Always Keep")
            await keepInInbox(decision, alsoAllowSender: true)
            statusLine = "Saved — always keep \(key)"
        case .alwaysFilter:
            senderNotes.removeAll { $0.sender.caseInsensitiveCompare(key) == .orderedSame }
            alwaysAllow.removeAll { $0.caseInsensitiveCompare(key) == .orderedSame }
            if !alwaysFilterSenders.contains(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) {
                alwaysFilterSenders.append(key)
            }
            persistState()
            store.appendLog("RULE  [\(decision.accountTag)] \(key) set to Always Filter")
            await filterNow(decision)
            statusLine = "Saved — always filter \(key)"
        }
    }

    /// 1.5.19: confirmation text for the Teach Why panel ("✓ Saved — always keep x@y").
    public static func behaviorSavedText(mode: SenderBehaviorMode, sender: String) -> String {
        switch mode {
        case .alwaysKeep: return "✓ Saved — always keep \(sender)"
        case .alwaysFilter: return "✓ Saved — always filter \(sender)"
        case .smartNote: return "✓ Saved — Smart Note for \(sender)"
        }
    }

    public func removeAlwaysFilterSender(_ sender: String) {
        alwaysFilterSenders.removeAll { $0.caseInsensitiveCompare(sender) == .orderedSame }
        persistState()
    }

    /// 1.5.22 (U1): mail arriving this long after an unsubscribe counts as the sender ignoring it
    /// (was 24 h; lists may take up to 2 days to process an opt-out).
    public static let unsubscribeGraceSeconds: TimeInterval = 48 * 3600

    public func isAlwaysFiltered(_ sender: String) -> Bool {
        let clean = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return !clean.isEmpty && alwaysFilterSenders.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame })
    }

    /// 1.5.22 (U1): the Ignoring tab's "Always Filter this sender" button.
    public func alwaysFilterSubscriptionSender(_ sender: String) {
        let clean = sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return }
        alwaysAllow.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        senderNotes.removeAll { $0.sender.caseInsensitiveCompare(clean) == .orderedSame }
        if !alwaysFilterSenders.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            alwaysFilterSenders.append(clean)
        }
        persistState()
        store.appendLog("RULE  \(clean) set to Always Filter (ignores unsubscribe)")
        statusLine = "Saved — always filter \(clean)"
    }

    /// 1.5.22 (U1): the Ignoring tab's "Stop filtering" button.
    public func stopFilteringSubscriptionSender(_ sender: String) {
        let clean = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        removeAlwaysFilterSender(clean)
        store.appendLog("RULE  \(clean.lowercased()) removed from Always Filter")
        statusLine = "Stopped filtering \(clean.lowercased())"
    }

    public func removeSenderNote(_ id: UUID) {
        senderNotes.removeAll { $0.id == id }
    }

    public func behaviorMode(for senderEmail: String) -> SenderBehaviorMode {
        let clean = senderEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !clean.isEmpty, senderNotes.contains(where: { $0.sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == clean }) {
            return .smartNote
        }
        if !clean.isEmpty,
           alwaysAllow.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            return .alwaysKeep
        }
        if !clean.isEmpty,
           alwaysFilterSenders.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            return .alwaysFilter
        }
        if PromptBuilder.matchingSenderNote(for: clean, in: senderNotes) != nil {
            return .smartNote
        }
        if !clean.isEmpty,
           alwaysAllow.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            return .alwaysKeep
        }
        if !clean.isEmpty,
           alwaysFilterSenders.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            return .alwaysFilter
        }
        if !clean.isEmpty,
           let latest = trainedExamples.first(where: { $0.sender.caseInsensitiveCompare(clean) == .orderedSame }),
           latest.verdict == .filter {
            return .alwaysFilter
        }
        return .smartNote
    }

    public func senderNote(for senderEmail: String) -> SenderNote? {
        PromptBuilder.matchingSenderNote(for: senderEmail, in: senderNotes)
    }

    public func applyAndTrainFlagged() async {
        await processPendingMoves(manual: true)
    }

    public func processPendingMoves(manual: Bool) async {
        guard !isScanning, !isMovingQueued else { return }

        let run = RunLog(manual ? "move manual" : "move retry", store: store)
        var outcome = "stopped early"
        defer { run.finish(outcome) }

        guard mailBridge.isMailRunning() else {
            if manual {
                statusLine = "Waiting for Mail.app"
                setAlert(AppAlert.friendly(accountTag: nil, rawError: "Mail.app is not running"))
            }
            outcome = "Mail.app not running"
            return
        }

        let pending = manual ? pendingFlaggedDecisions() : autoRetryCandidates()
        guard !pending.isEmpty else {
            if manual { statusLine = "No flagged items waiting to move" }
            outcome = "nothing pending"
            return
        }

        if manual {
            backoffUntilByAccount.removeAll()
        }

        isMovingQueued = true
        if manual {
            statusLine = "Moving \(pending.count) queued message(s)…"
        }
        defer { isMovingQueued = false }

        struct GroupKey: Hashable {
            let accountName: String
            let destinationFolder: String
        }
        var grouped: [GroupKey: [FilterDecision]] = [:]
        for item in pending {
            if !manual, let until = backoffUntilByAccount[item.accountName], Date() < until {
                continue
            }
            grouped[GroupKey(accountName: item.accountName, destinationFolder: item.destinationFolder), default: []].append(item)
        }
        guard !grouped.isEmpty else {
            outcome = "backed off"
            return
        }

        let orderedGroups = grouped.sorted { lhs, rhs in
            lhs.key.accountName < rhs.key.accountName
        }

        var totalMoved = 0
        var hadError = false
        for (group, items) in orderedGroups {
            let groupTag = items.first?.accountTag ?? group.accountName
            let totalBefore = totalMoved
            let outcome = await moveInBatches(
                ids: items.map(\.messageID), accountName: group.accountName, destination: group.destinationFolder,
                scanWindow: manual ? 250 : 60, timeoutSeconds: manual ? 45 : 20,
                status: { _, movedSoFar in "Moving \(groupTag): \(totalBefore + movedSoFar)/\(pending.count)…" },
                onBatch: { moved, groupTotal in
                    self.clearAlert(idPrefix: "timeout-\(groupTag)")
                    self.clearAlert(idPrefix: "error-\(groupTag)")
                    return "BATCH [\(groupTag)] moved=\(moved) total=\(groupTotal)/\(items.count) -> \(group.destinationFolder)"
                }
            )
            let groupMoved = outcome.moved
            totalMoved += outcome.moved
            if let error = outcome.error {
                hadError = true
                backoffUntilByAccount[group.accountName] = Date().addingTimeInterval(300)
                incrementRetryAttempts(ids: outcome.remaining, accountName: group.accountName, manual: manual)
                setAlert(AppAlert.friendly(accountTag: groupTag, rawError: error.localizedDescription))
                statusLine = "Move queued (\(totalMoved)/\(pending.count) moved): \(error.localizedDescription)"
                store.appendLog("ERROR batch move [\(groupTag)]: \(error.localizedDescription)")
            }
        }

        persistState()
        if !hadError && totalMoved > 0 {
            clearAlert()
            if totalMoved == pending.count {
                statusLine = "Moved \(totalMoved) of \(pending.count)"
            } else {
                statusLine = "Moved \(totalMoved) of \(pending.count) (\(pending.count - totalMoved) not in recent Inbox)"
            }
        }
        outcome = "moved \(totalMoved)/\(pending.count)\(hadError ? " (with error)" : "")"
    }

    public func processPendingRestores() async {
        guard !isScanning, !isMovingQueued else { return }
        guard mailBridge.isMailRunning() else { return }
        let restores = pendingRestoreCandidates()
        guard !restores.isEmpty else { return }

        let run = RunLog("restore retry", store: store)
        var outcome = "none restored"
        defer { run.finish(outcome) }

        var restoredCount = 0
        for item in restores {
            if let until = backoffUntilByAccount[item.accountName], Date() < until {
                continue
            }
            do {
                try await mailBridge.moveMessage(
                    messageID: item.messageID,
                    accountName: item.accountName,
                    fromMailbox: item.destinationFolder,
                    toMailbox: "INBOX",
                    scanWindow: 250,
                    timeoutSeconds: 30
                )
                if let idx = decisions.firstIndex(where: { $0.id == item.id }) {
                    decisions[idx].reason = "Restored to Inbox"
                    decisions[idx].restoreAttempts = nil
                    decisions[idx].restoreFirstTry = nil
                }
                restoredCount += 1
                clearAlert(idPrefix: "timeout-\(item.accountTag)")
                clearAlert(idPrefix: "error-\(item.accountTag)")
                store.appendLog("RESTORE [\(item.accountTag)] \(item.logRef) -> INBOX")
            } catch {
                if let idx = decisions.firstIndex(where: { $0.id == item.id }) {
                    let next = (decisions[idx].restoreAttempts ?? 1) + 1
                    decisions[idx].restoreAttempts = next
                    let expired = next >= 5 || (decisions[idx].restoreFirstTry.map { Date().timeIntervalSince($0) >= 6 * 3600 } ?? false)
                    if expired {
                        decisions[idx].reason = "Kept & allowed (restore manually from \(item.destinationFolder))"
                    }
                }
                setAlert(AppAlert.friendly(accountTag: item.accountTag, rawError: error.localizedDescription))
                store.appendLog("ERROR restore retry [\(item.accountTag)] \(item.logRef): \(error.localizedDescription)")
            }
        }
        if restoredCount > 0 {
            clearAlert()
            statusLine = "Restored \(restoredCount) message(s) to Inbox"
        }
        persistState()
        outcome = "restored \(restoredCount)/\(restores.count)"
    }

    public func openInMail(_ decision: FilterDecision) async {
        let box = decision.status == .moved ? decision.destinationFolder : "INBOX"
        do {
            try await mailBridge.openMessage(
                messageID: decision.messageID,
                accountName: decision.accountName,
                mailboxName: box
            )
        } catch {
            statusLine = "Could not open in Mail: \(error.localizedDescription)"
        }
    }

    public func addRule(title: String, details: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let d = details.trimmingCharacters(in: .whitespacesAndNewlines)
        rules.append(FilterRule(title: t, details: d.isEmpty ? t : d, enabled: true))
    }

    public func removeRule(_ id: UUID) {
        rules.removeAll { $0.id == id }
    }

    public func addAllowEntry(_ entry: String) {
        let cleaned = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard !alwaysAllow.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) else { return }
        alwaysAllow.append(cleaned)
    }

    public func removeAllowEntry(_ entry: String) {
        alwaysAllow.removeAll { $0 == entry }
    }

    public func addNuancedDomain(_ entry: String) {
        let cleaned = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return }
        guard !nuancedDomains.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) else { return }
        nuancedDomains.append(cleaned)
    }

    public func removeNuancedDomain(_ entry: String) {
        nuancedDomains.removeAll { $0 == entry }
    }

    public func removeTrainedExample(_ id: UUID) {
        trainedExamples.removeAll { $0.id == id }
    }

    private func markRemainingForAutoRetry(ids: [String], accountName: String) {
        let set = Set(ids)
        let now = Date()
        for idx in decisions.indices where set.contains(decisions[idx].messageID) && decisions[idx].accountName == accountName && decisions[idx].status == .wouldMove {
            decisions[idx].autoMoveAttempts = decisions[idx].autoMoveAttempts ?? 1
            decisions[idx].autoMoveFirstTry = decisions[idx].autoMoveFirstTry ?? now
        }
    }

    private func incrementRetryAttempts(ids: [String], accountName: String, manual: Bool) {
        let set = Set(ids)
        let now = Date()
        for idx in decisions.indices where set.contains(decisions[idx].messageID) && decisions[idx].accountName == accountName && decisions[idx].status == .wouldMove {
            if manual && decisions[idx].autoMoveAttempts == nil {
                decisions[idx].autoMoveAttempts = 1
                decisions[idx].autoMoveFirstTry = now
            } else {
                let next = (decisions[idx].autoMoveAttempts ?? 0) + 1
                decisions[idx].autoMoveAttempts = next
                decisions[idx].autoMoveFirstTry = decisions[idx].autoMoveFirstTry ?? now
                let expired = next >= 5 || (decisions[idx].autoMoveFirstTry.map { now.timeIntervalSince($0) >= 6 * 3600 } ?? false)
                if expired {
                    decisions[idx].reason = "Not moved — still in Inbox"
                }
            }
        }
    }

    private func markNotFoundInInbox(ids: [String], accountName: String, scanWindow: Int = 60) {
        let set = Set(ids)
        for idx in decisions.indices where set.contains(decisions[idx].messageID) && decisions[idx].accountName == accountName && decisions[idx].status == .wouldMove {
            decisions[idx].notFoundInInbox = true
            decisions[idx].autoMoveAttempts = 5
            decisions[idx].reason = "Not found in the newest \(scanWindow) Inbox messages"
        }
    }

    private func snippetIfNeeded(
        for msg: IncomingMessage,
        account: AccountConfig,
        settings: FilterSettings
    ) async -> String? {
        if !msg.snippet.isEmpty {
            return msg.snippet
        }
        // 0ms deterministic rules never need an AppleScript body fetch.
        if PromptBuilder.shouldBypass(message: msg, settings: settings) != nil ||
            PromptBuilder.shouldAutoFilter(message: msg, settings: settings) != nil {
            return ""
        }
        let nuanced = PromptBuilder.isNuancedSender(msg.senderEmail, settings: settings)
        guard settings.includeMessageBody || nuanced else { return "" }
        for attempt in 0..<2 {
            if case .text(let s) = await mailBridge.fetchMessageSnippetResult(messageID: msg.messageID, accountName: account.id) {
                bodyAttempts[msg.messageID] = nil
                return s
            }
            if attempt == 0 {
                try? await Task.sleep(for: .seconds(2))
            }
        }
        guard nuanced else { return "" }
        bodyAttempts[msg.messageID, default: 0] += 1
        return nil
    }

    private func classifyOnly(
        message: IncomingMessage,
        account: AccountConfig,
        settings: FilterSettings
    ) async -> FilterDecision? {
        let usedNuanced = PromptBuilder.isNuancedSender(message.senderEmail, settings: settings)
        do {
            let result = try await classifier.classify(message: message, settings: settings)
            let status: DecisionStatus = result.shouldFilter ? .wouldMove : .kept
            let decision = FilterDecision(
                messageID: message.messageID,
                accountName: account.id,
                accountTag: account.shortTag,
                senderName: message.senderName,
                senderEmail: message.senderEmail,
                subject: message.subject,
                receivedAt: message.receivedAt,
                status: status,
                matchedRule: result.matchedRule,
                reason: result.reason,
                confidence: result.confidence,
                destinationFolder: account.destinationFolder,
                engineUsed: result.engineUsed,
                latencyMs: result.latencyMs,
                decisionNote: result.traceNote.isEmpty ? nil : result.traceNote,
                usedNuancedContext: usedNuanced
            )
            if result.shouldFilter {
                store.appendLog("FLAG  [\(account.shortTag)] \(decision.logRef) rule=\(result.matchedRule ?? "-") conf=\(result.confidence) engine=\(result.engineUsed) ms=\(result.latencyMs)")
            } else {
                store.appendLog("KEPT  [\(account.shortTag)] \(decision.logRef) conf=\(result.confidence) engine=\(result.engineUsed) ms=\(result.latencyMs)")
            }
            return decision
        } catch AIClassifierError.retryLater(let why) {
            store.appendLog("AI    retry later [\(account.shortTag)]: \(why)")
            return nil
        } catch {
            let fallback = FilterDecision(
                messageID: message.messageID,
                accountName: account.id,
                accountTag: account.shortTag,
                senderName: message.senderName,
                senderEmail: message.senderEmail,
                subject: message.subject,
                receivedAt: message.receivedAt,
                status: .kept,
                matchedRule: nil,
                reason: error.localizedDescription,
                confidence: 50,
                destinationFolder: account.destinationFolder,
                engineUsed: "Apple Intelligence",
                usedNuancedContext: usedNuanced
            )
            store.appendLog("ERROR classify [\(account.shortTag)] \(fallback.logRef): \(error.localizedDescription)")
            return fallback
        }
    }

    private func startMailKitListener() {
        if let observer = mailKitObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        // Zero-payload ping: ignore notification.object so external processes cannot forge or hijack events.
        mailKitObserver = DistributedNotificationCenter.default().addObserver(
            forName: MailKitIncomingEvent.notificationName,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor [weak self] in
                await self?.drainMailKitDropBox()
            }
        }
    }

    public func drainMailKitDropBox(from directory: URL? = nil) async {
        let events = MailKitDropBox.drainEvents(from: directory ?? dropBoxDirectory)
        for event in events {
            await handleMailKitEvent(event)
        }
    }

    public func handleMailKitEvent(_ event: MailKitIncomingEvent) async {
        lastMailKitTriggerDate = Date()
        mailKitTriggerCount += 1
        guard !paused else { return }
        lastActiveAt = Date()

        let run = RunLog("mailkit", store: store)
        var outcome = "ignored"
        defer { run.finish(outcome) }

        guard !event.messageID.isEmpty else {
            outcome = "missing messageID"
            return
        }

        if let pre = event.precomputedDecision {
            guard claim(event.messageID) else {
                outcome = "already seen or in flight"
                return
            }
            defer { release(event.messageID) }

            var stored = pre
            if stored.status == .wouldMove && !dryRun && !paused {
                stored.autoMoveAttempts = stored.autoMoveAttempts ?? 1
                stored.autoMoveFirstTry = stored.autoMoveFirstTry ?? Date()
            }
            upsertDecision(stored)
            recordSubscriptionIfPresent(event: event, decision: stored)
            if stored.status == .kept {
                await handleServerJunkIfNeeded(event: event, decision: stored)
            }
            markSeen(stored.messageID)
            schedulePersistState()
            if stored.status == .wouldMove && !dryRun && !paused {
                scheduleQueuedMoveFlush(delaySeconds: 1.5)
            }
            if stored.status == .moved {
                clearAlert()
                statusLine = "MailKit moved 1 (\(stored.accountTag))"
                store.appendLog("MAILKIT-NATIVE [\(stored.accountTag)] \(stored.logRef) moved -> \(stored.destinationFolder) engine=\(stored.engineUsed ?? "-")")
                outcome = "moved (native)"
            } else {
                store.appendLog("MAILKIT-NATIVE [\(stored.accountTag)] \(stored.logRef) \(stored.status.rawValue) engine=\(stored.engineUsed ?? "-")")
                outcome = "\(stored.status.rawValue) (native)"
            }
            return
        }

        let maxAgeSeconds = Double(max(1, maxAgeHours)) * 3600
        guard Date().timeIntervalSince(event.receivedAt) <= maxAgeSeconds else {
            outcome = "older than lookback"
            return
        }

        let settingsSnapshot = currentSettings()
        guard let account = AccountMatcher.matchAccount(for: event.recipientEmails, in: settingsSnapshot.accounts) else {
            outcome = "no matching enabled account"
            return
        }

        guard claim(event.messageID) else {
            outcome = "already seen or in flight"
            return
        }
        defer { release(event.messageID) }

        let parsedSender = SenderParser.parse(event.senderRaw)
        var msg = IncomingMessage(
            messageID: event.messageID,
            accountName: account.id,
            senderRaw: event.senderRaw,
            senderName: parsedSender.name,
            senderEmail: parsedSender.email,
            subject: event.subject.isEmpty ? "(No Subject)" : event.subject,
            snippet: event.snippet ?? "",
            receivedAt: event.receivedAt,
            wasRepliedTo: false
        )

        guard let snippet = await snippetIfNeeded(for: msg, account: account, settings: settingsSnapshot) else {
            outcome = "waiting for snippet"
            return
        }
        msg.snippet = snippet

        guard var decision = await classifyOnly(message: msg, account: account, settings: settingsSnapshot) else {
            outcome = "deferred by AI"
            return
        }
        upsertDecision(decision)
        recordSubscriptionIfPresent(event: event, decision: decision)
        if decision.status == .kept {
            await handleServerJunkIfNeeded(event: event, decision: decision)
        }
        markSeen(msg.messageID)
        schedulePersistState()

        if decision.status == .wouldMove && !settingsSnapshot.dryRun {
            // Brief settle pause so Mail indexes the just-received message before moving.
            try? await Task.sleep(for: .seconds(2))
            isMovingQueued = true
            defer { isMovingQueued = false }
            do {
                try await mailBridge.moveMessage(
                    messageID: msg.messageID,
                    accountName: account.id,
                    fromMailbox: "INBOX",
                    toMailbox: account.destinationFolder,
                    scanWindow: 30,
                    timeoutSeconds: 25
                )
                decision.status = .moved
                if let idx = decisions.firstIndex(where: { $0.id == decision.id }) {
                    decisions[idx].status = .moved
                    decisions[idx].autoMoveAttempts = nil
                    decisions[idx].autoMoveFirstTry = nil
                }
                persistState()
                clearAlert()
                statusLine = "MailKit moved 1 (\(account.shortTag))"
                store.appendLog("MAILKIT [\(account.shortTag)] \(decision.logRef) moved -> \(account.destinationFolder)")
                outcome = "moved"
            } catch {
                if let idx = decisions.firstIndex(where: { $0.id == decision.id }) {
                    decisions[idx].autoMoveAttempts = 1
                    decisions[idx].autoMoveFirstTry = Date()
                }
                persistState()
                setAlert(AppAlert.friendly(accountTag: account.shortTag, rawError: error.localizedDescription))
                statusLine = "Queued 1 move (\(account.shortTag))"
                store.appendLog("MAILKIT [\(account.shortTag)] \(decision.logRef) move deferred: \(error.localizedDescription)")
                outcome = "move queued"
            }
        } else {
            persistState()
            store.appendLog("MAILKIT [\(account.shortTag)] \(decision.logRef) \(decision.status.rawValue)")
            outcome = decision.status.rawValue
        }
    }

    private func claim(_ messageID: String) -> Bool {
        guard !seenMessageIDs.contains(messageID), !inFlightMessageIDs.contains(messageID) else {
            return false
        }
        inFlightMessageIDs.insert(messageID)
        return true
    }

    private func release(_ messageID: String) {
        inFlightMessageIDs.remove(messageID)
    }

    private func upsertDecision(_ decision: FilterDecision) {
        if let idx = decisions.firstIndex(where: { $0.messageID == decision.messageID && $0.accountName == decision.accountName }) {
            guard !decisions[idx].isUserOverridden else { return }
            decisions[idx] = decision
        } else {
            decisions.insert(decision, at: 0)
            if decisions.count > 2000 {
                decisions = Array(decisions.prefix(2000))
            }
            if decision.status == .kept {
                onKeptNotification?(decision)
            }
        }
    }

    private func mergeDiscoveredAccounts(_ discovered: [AccountConfig]) {
        var merged: [AccountConfig] = []
        for d in discovered {
            if var existing = accounts.first(where: { $0.id == d.id }) {
                existing.emailHint = d.emailHint.isEmpty ? existing.emailHint : d.emailHint
                var folders = d.availableFolders
                if !folders.contains(where: { $0.caseInsensitiveCompare(existing.destinationFolder) == .orderedSame }) {
                    folders.insert(existing.destinationFolder, at: 0)
                }
                existing.availableFolders = folders
                merged.append(existing)
            } else {
                merged.append(d)
            }
        }
        accounts = merged
    }

    private func markSeen(_ messageID: String) {
        if seenMessageIDs.insert(messageID).inserted {
            seenOrder.append(messageID)
            if seenOrder.count > 5000 {
                let drop = seenOrder.removeFirst()
                seenMessageIDs.remove(drop)
            }
        }
    }

    private func currentSettings() -> FilterSettings {
        FilterSettings(
            dryRun: dryRun,
            paused: paused,
            pollIntervalSeconds: pollIntervalSeconds,
            protectRepliedThreads: protectRepliedThreads,
            ollamaFallbackEnabled: ollamaFallbackEnabled,
            ollamaModel: ollamaModel,
            maxMessagesPerAccount: maxMessagesPerAccount,
            maxAgeHours: maxAgeHours,
            includeMessageBody: includeMessageBody,
            accounts: accounts,
            rules: rules,
            alwaysAllow: alwaysAllow,
            alwaysFilterSenders: alwaysFilterSenders,
            nuancedDomains: nuancedDomains,
            trainedExamples: trainedExamples,
            senderNotes: senderNotes,
            excludedContactEmails: excludedContactEmails,
            subscriptions: subscriptions,
            knownSenders: cachedKnownSenders
        )
    }

    private func persistSettingsIfReady() {
        guard isBootstrapped else { return }
        persistState()
    }

    private func schedulePersistState() {
        guard isBootstrapped else { return }
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.persistState()
        }
    }

    private func persistState() {
        persistTask?.cancel()
        let settings = currentSettings()
        let state = PersistedState(
            settings: settings,
            decisions: decisions,
            seenMessageIDs: seenOrder,
            lastScanDate: lastScanDate,
            junkFindings: junkFindings,
            junkLastCheck: junkLastCheck,
            checkedJunkIDs: checkedJunkOrder,
            authservIDs: authservIDs
        )
        store.saveAsync(state)
        syncExtensionConfig(with: settings)
    }

    private func syncExtensionConfig(with settings: FilterSettings? = nil) {
        let resolved = settings ?? currentSettings()
        let hashes = cachedKnownSenders.map { MailKitDropBox.hashEmail($0) }.filter { !$0.isEmpty }.sorted()
        let config = ExtensionConfig(settings: resolved, knownSenderHashes: hashes, updatedAt: Date(timeIntervalSince1970: 0))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let digest = try? encoder.encode(config)
        if let digest, digest == lastExtensionConfigData {
            return
        }
        lastExtensionConfigData = digest
        let dir = configContainerDirectory
        // Claude S2: a serial queue keeps config.json writes in the order they were made.
        Self.configWriteQueue.async { [weak self] in
            if !MailKitDropBox.writeConfig(config, to: dir) {
                // Failed write: forget the digest so the next sync retries instead of skipping as "unchanged".
                Task { @MainActor [weak self] in self?.lastExtensionConfigData = nil }
            }
        }
    }

    /// Strict auto-retry candidates (Claude B1): only failed live Auto-Move rows (or explicit user Filter), capped at 5 attempts / 6h.
    public func autoRetryCandidates(now: Date = Date()) -> [FilterDecision] {
        decisions.filter { d in
            guard d.status == .wouldMove,
                  (!d.isUserOverridden || d.isUserFiltered),
                  d.notFoundInInbox != true,
                  let attempts = d.autoMoveAttempts, attempts > 0, attempts < 5,
                  let first = d.autoMoveFirstTry, now.timeIntervalSince(first) < 6 * 3600 else {
                return false
            }
            return true
        }
    }

    /// Failed Inbox restores waiting for automatic retry (Claude H1).
    public func pendingRestoreCandidates(now: Date = Date()) -> [FilterDecision] {
        decisions.filter { d in
            guard d.status == .undone,
                  let attempts = d.restoreAttempts, attempts > 0, attempts < 5,
                  let first = d.restoreFirstTry, now.timeIntervalSince(first) < 6 * 3600 else {
                return false
            }
            return true
        }
    }

    /// Rows shown to the human for Move Flagged / Move Now. Never includes AI-kept rows.
    public func pendingFlaggedDecisions() -> [FilterDecision] {
        decisions.filter { ($0.status == .wouldMove || $0.status == .error) && (!$0.isUserOverridden || $0.isUserFiltered) && $0.notFoundInInbox != true }
    }

    private func recomputeCounts() {
        let cal = Calendar.current
        let now = Date()
        let todayAll = decisions.filter { cal.isDateInToday($0.processedAt) }
        todayTotalCount = todayAll.count
        todayFilteredDecisions = todayAll.filter { $0.status.isFilteredOrWouldMove }

        var countsByTag: [String: Int] = [:]
        var tagOrder: [String] = []
        for acct in accounts {
            if !tagOrder.contains(acct.shortTag) {
                tagOrder.append(acct.shortTag)
                countsByTag[acct.shortTag] = 0
            }
        }
        for d in todayFilteredDecisions {
            if countsByTag[d.accountTag] == nil {
                tagOrder.append(d.accountTag)
            }
            countsByTag[d.accountTag, default: 0] += 1
        }
        todayFilteredByAccount = tagOrder.map { AccountStat(id: $0, tag: $0, count: countsByTag[$0] ?? 0) }

        let todayStart = cal.startOfDay(for: now)
        let symbols = cal.veryShortWeekdaySymbols
        var stats: [DailyFilterStat] = []
        for offset in -6...0 {
            guard let dayDate = cal.date(byAdding: .day, value: offset, to: todayStart) else { continue }
            let dayCount = decisions.filter {
                $0.status.isFilteredOrWouldMove && cal.isDate($0.processedAt, inSameDayAs: dayDate)
            }.count
            let weekdayIdx = max(0, min(symbols.count - 1, cal.component(.weekday, from: dayDate) - 1))
            let label = offset == 0 ? "Today" : symbols[weekdayIdx]
            stats.append(DailyFilterStat(id: "\(offset)", label: label, count: dayCount, isToday: offset == 0))
        }
        weekDailyStats = stats
        weekFilteredTotal = stats.reduce(0) { $0 + $1.count }

        wouldMoveCount = decisions.filter { $0.status.isFilteredOrWouldMove }.count
        let pending = pendingFlaggedDecisions()
        pendingFlaggedCount = pending.count
        let folders = Set(pending.map(\.destinationFolder)).sorted()
        if folders.isEmpty {
            let acctFolders = Set(accounts.filter(\.enabled).map(\.destinationFolder)).sorted()
            pendingTargetFoldersSummary = acctFolders.isEmpty ? "Junk" : acctFolders.joined(separator: " / ")
        } else {
            pendingTargetFoldersSummary = folders.joined(separator: " / ")
        }

        // AI Insights metrics (Last 7 days)
        guard let sevenDaysAgo = cal.date(byAdding: .day, value: -6, to: todayStart) else { return }
        let weekDecisions = decisions.filter { $0.processedAt >= sevenDaysAgo }
        var rulesCount = 0
        var aiCount = 0
        var noteCount = 0
        var latencySum = 0
        var latencyItems = 0
        var aiOverrides = 0
        var aiEvaluated = 0

        for d in weekDecisions {
            let eng = (d.engineUsed ?? "").lowercased()
            let countedOverride = d.isUserOverridden && d.notFoundInInbox != true
            if d.usedNuancedContext == true || eng.contains("note") {
                noteCount += 1
                aiEvaluated += 1
                if countedOverride { aiOverrides += 1 }
            } else if eng.contains("apple") || eng.contains("ollama") || (eng.isEmpty && (d.confidence < 100 || countedOverride)) {
                aiCount += 1
                aiEvaluated += 1
                if countedOverride { aiOverrides += 1 }
            } else {
                rulesCount += 1
            }
            if let ms = d.latencyMs, ms > 0 {
                latencySum += ms
                latencyItems += 1
            }
        }

        ruleDecisionCount = rulesCount
        aiDecisionCount = aiCount
        aiNoteDecisionCount = noteCount
        aiTotalEvaluated = aiEvaluated
        aiOverrideCount = aiOverrides
        aiAgreementPercent = aiEvaluated > 0
            ? max(0, min(100, Int((Double(aiEvaluated - aiOverrides) / Double(aiEvaluated) * 100.0).rounded())))
            : 100
        avgAILatencyMs = latencyItems > 0 ? latencySum / latencyItems : 0

        var trend: [DailyAccuracyStat] = []
        for offset in -6...0 {
            guard let dayDate = cal.date(byAdding: .day, value: offset, to: todayStart) else { continue }
            let dayAI = weekDecisions.filter { d in
                guard cal.isDate(d.processedAt, inSameDayAs: dayDate) else { return false }
                let eng = (d.engineUsed ?? "").lowercased()
                return d.usedNuancedContext == true || eng.contains("apple") || eng.contains("ollama") || eng.contains("note") || (eng.isEmpty && (d.confidence < 100 || d.isUserOverridden))
            }
            let total = dayAI.count
            let overridden = dayAI.filter { $0.isUserOverridden && $0.notFoundInInbox != true }.count
            let pct = total > 0 ? Int((Double(total - overridden) / Double(total) * 100.0).rounded()) : 100
            let weekdayIdx = max(0, min(symbols.count - 1, cal.component(.weekday, from: dayDate) - 1))
            let label = offset == 0 ? "Today" : symbols[weekdayIdx]
            trend.append(DailyAccuracyStat(id: "\(offset)", label: label, percent: pct, totalAI: total))
        }
        aiDailyAgreementTrend = trend
    }

    private func startPollingLoop() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let configured = self.pollIntervalSeconds > 0
                    ? max(15, self.pollIntervalSeconds)
                    : (self.mailKitTriggerCount > 0 ? 900 : 120)
                let mailKitFresh = self.lastMailKitTriggerDate.map { Date().timeIntervalSince($0) < 30 * 60 } ?? false
                let sleepDuration = mailKitFresh ? max(configured, 600) : configured
                try? await Task.sleep(for: .seconds(sleepDuration))
                guard !Task.isCancelled else { break }
                if self.lastKnownSendersRefresh.map({ Date().timeIntervalSince($0) >= 6 * 3600 }) ?? true {
                    await self.refreshKnownSenders(requestContactsPrompt: false)
                }
                if self.paused { continue }
                if self.pollIntervalSeconds == 0 && self.mailKitTriggerCount > 0 && mailKitFresh {
                    continue
                }
                await self.scanNow(manual: false)
            }
        }
    }

    private func scheduleQueuedMoveFlush(delaySeconds: Double) {
        guard !paused, !dryRun else { return }
        queuedFlushTask?.cancel()
        queuedFlushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self else { return }
            if !self.paused && !self.dryRun && !self.autoRetryCandidates().isEmpty {
                await self.processPendingMoves(manual: false)
            }
        }
    }

    private func startWakeObserver() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                MailKitDropBox.writeHeartbeat(to: self.configContainerDirectory)
                let gapReference = self.lastActiveAt
                guard !self.paused else { return }
                let check = InboxCatchUp.parameters(
                    lastActive: gapReference,
                    maxAgeHours: self.maxAgeHours,
                    maxMessagesPerAccount: self.maxMessagesPerAccount,
                    manual: false,
                    forceCatchUp: true
                )
                if check.isCatchUp {
                    self.scheduleCatchUpScan(gapReference: gapReference, delaySeconds: 15)
                }
            }
        }
    }

    private func scheduleCatchUpScan(gapReference: Date?, delaySeconds: Double) {
        wakeCatchUpTask?.cancel()
        wakeCatchUpTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self, !self.paused else { return }
            await self.scanNow(manual: false, catchUpSince: gapReference)
        }
    }

    private func startQueueRetryLoop() {
        queueRetryTask?.cancel()
        queueRetryTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { break }
                tick += 1
                if tick % 10 == 0 {
                    MailKitDropBox.writeHeartbeat(to: self.configContainerDirectory)
                }
                self.updateDockBadge()
                if self.paused { continue }
                self.lastActiveAt = Date()
                if !self.dryRun && !self.autoRetryCandidates().isEmpty {
                    await self.processPendingMoves(manual: false)
                }
                if !self.pendingRestoreCandidates().isEmpty {
                    await self.processPendingRestores()
                }
            }
        }
    }

    private func reevaluateDecisionWithSmartNote(id: UUID) async {
        guard let idx = decisions.firstIndex(where: { $0.id == id }) else { return }
        let current = decisions[idx]
        var snippet = ""
        if current.status == .kept && mailBridge.isMailRunning() {
            if case .text(let fetched) = await mailBridge.fetchMessageSnippetResult(
                messageID: current.messageID,
                accountName: current.accountName
            ) {
                snippet = fetched
            }
        }
        let msg = IncomingMessage(
            messageID: current.messageID,
            accountName: current.accountName,
            senderRaw: current.senderName.isEmpty ? current.senderEmail : "\(current.senderName) <\(current.senderEmail)>",
            senderName: current.senderName,
            senderEmail: current.senderEmail,
            subject: current.subject,
            snippet: snippet,
            receivedAt: current.receivedAt,
            wasRepliedTo: false
        )
        let settingsSnapshot = currentSettings()
        do {
            let result = try await classifier.classify(message: msg, settings: settingsSnapshot)
            guard let refreshedIdx = decisions.firstIndex(where: { $0.id == id }) else { return }
            var updated = decisions[refreshedIdx]
            updated.matchedRule = result.matchedRule
            updated.reason = result.reason
            updated.confidence = result.confidence
            updated.latencyMs = result.latencyMs
            updated.engineUsed = result.engineUsed
            updated.usedNuancedContext = true

            if !result.shouldFilter && (updated.status == .moved || updated.status == .wouldMove) {
                let wasMoved = (updated.status == .moved)
                updated.status = wasMoved ? .undone : .kept
                updated.autoMoveAttempts = nil
                updated.autoMoveFirstTry = nil
                updated.notFoundInInbox = nil
                if wasMoved {
                    if mailBridge.isMailRunning() {
                        do {
                            try await mailBridge.moveMessage(
                                messageID: updated.messageID,
                                accountName: updated.accountName,
                                fromMailbox: updated.destinationFolder,
                                toMailbox: "INBOX",
                                scanWindow: 150,
                                timeoutSeconds: 25
                            )
                            updated.restoreAttempts = nil
                            updated.restoreFirstTry = nil
                            updated.decisionNote = "Re-checked with your Smart Note — restored to Inbox"
                            statusLine = "Restored \(updated.senderName) per Smart Note"
                            store.appendLog("NOTE  [\(updated.accountTag)] \(updated.logRef) re-checked -> restored")
                        } catch {
                            updated.restoreAttempts = 1
                            updated.restoreFirstTry = Date()
                            updated.decisionNote = "Re-checked with your Smart Note — queued to restore to Inbox"
                            statusLine = "Queued restore for \(updated.senderName) per Smart Note"
                            store.appendLog("NOTE  [\(updated.accountTag)] \(updated.logRef) re-checked -> restore queued: \(error.localizedDescription)")
                        }
                    } else {
                        updated.restoreAttempts = 1
                        updated.restoreFirstTry = Date()
                        updated.decisionNote = "Re-checked with your Smart Note — queued to restore when Mail opens"
                        statusLine = "Queued restore for \(updated.senderName) per Smart Note"
                    }
                } else {
                    updated.decisionNote = "Re-checked with your Smart Note — kept in Inbox"
                    statusLine = "Kept \(updated.senderName) per Smart Note"
                }
            } else if result.shouldFilter && updated.status == .kept {
                updated.status = .wouldMove
                updated.notFoundInInbox = nil
                updated.decisionNote = "Re-checked with your Smart Note — queued to filter"
                if !dryRun {
                    updated.autoMoveAttempts = 1
                    updated.autoMoveFirstTry = Date()
                    scheduleQueuedMoveFlush(delaySeconds: 1.5)
                }
                statusLine = "Queued \(updated.senderName) per Smart Note"
                store.appendLog("NOTE  [\(updated.accountTag)] \(updated.logRef) re-checked -> queued")
            } else {
                updated.decisionNote = "Re-checked with your Smart Note: \(result.reason) (\(result.confidence)%)"
            }

            decisions[refreshedIdx] = updated
            persistState()
        } catch {
            store.appendLog("WARN  Smart Note re-check failed: \(error.localizedDescription)")
        }
    }

    func sweepAgedSmartNoteDecisions() async {
        guard !dryRun else { return }
        let now = Date()
        if let lastSweep = lastAgeSweepDate, now.timeIntervalSince(lastSweep) < 12 * 3600 {
            return
        }
        lastAgeSweepDate = now

        // Claude R1: deterministic, no AI call. Only rows MailFilter kept on its own (never ones the user
        // clicked Keep on), older than the note's explicit "Filter after" days, and not receipts/codes/replies.
        // 1.5.12 (Kurt): aged rows move automatically through the normal capped auto-move queue.
        let retentionNotes = senderNotes.filter { PromptBuilder.effectiveRetentionDays($0) != nil }
        guard !retentionNotes.isEmpty else { return }

        var queuedAny = false
        for idx in decisions.indices {
            let d = decisions[idx]
            guard d.status == .kept, !d.isUserOverridden, d.userOverride != true,
                  !PromptBuilder.hasAgeProtectedSubject(d.subject),
                  let note = PromptBuilder.matchingSenderNote(for: d.senderEmail, in: retentionNotes),
                  let days = PromptBuilder.effectiveRetentionDays(note),
                  now.timeIntervalSince(d.receivedAt) >= TimeInterval(days) * 86400 else { continue }
            let ageDays = Int(now.timeIntervalSince(d.receivedAt) / 86400)
            decisions[idx].status = .wouldMove
            decisions[idx].matchedRule = "Smart Note age limit"
            decisions[idx].reason = "Older than \(days)-day Smart Note limit (\(ageDays) days old)"
            decisions[idx].userOverride = nil
            decisions[idx].autoMoveAttempts = 1
            decisions[idx].autoMoveFirstTry = now
            decisions[idx].notFoundInInbox = nil
            decisions[idx].decisionNote = "Aged out per Smart Note"
            queuedAny = true
            store.appendLog("AGE   [\(d.accountTag)] \(d.logRef) aged out per Smart Note (\(days)d), moving")
        }
        if queuedAny {
            persistState()
            scheduleQueuedMoveFlush(delaySeconds: 1.5)
        }
    }

    private func handleServerJunkIfNeeded(event: MailKitIncomingEvent, decision: FilterDecision) async {
        guard let serverJunk = event.serverJunkFolder?.trimmingCharacters(in: .whitespacesAndNewlines),
              !serverJunk.isEmpty,
              decision.status == .kept,
              let idx = decisions.firstIndex(where: { $0.id == decision.id }) else {
            return
        }
        let settingsSnapshot = currentSettings()
        let emailLow = decision.senderEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let domainLow = emailLow.split(separator: "@").last.map(String.init) ?? ""
        // Claude J1: the server junked this, often because the From address is forged. Rescue only an
        // exact-address Always Allow entry on mail the receiving server authenticated; otherwise label only.
        let exactAddressAllowed = !emailLow.isEmpty && settingsSnapshot.alwaysAllow.contains { entry in
            entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == emailLow
        }
        let anyAllowMatch = exactAddressAllowed || decision.reason.hasPrefix("Always Allow")
            || settingsSnapshot.alwaysAllow.contains { entry in
                let e = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !e.isEmpty && !domainLow.isEmpty && (e == domainLow || e == "@\(domainLow)")
            }
        // 1.5.21: MailKit's header list loses order and iCloud's first Authentication-Results is BIMI, so the old
        // event.senderAuthenticated never verified iCloud mail. Read the raw headers from Mail instead and trust
        // only the receiving server's own block (learned authserv-id), same as the Junk check.
        var isVerifiedRescue = false
        if exactAddressAllowed {
            // 1.5.24 (review): learn here too, so accounts without a Junk folder in the list still verify.
            await learnAuthservIDsIfNeeded(accountID: decision.accountName, tag: decision.accountTag)
            let got = (try? await mailBridge.fetchAuthenticationResults(messageIDs: [decision.messageID], accountName: decision.accountName, mailboxName: serverJunk)) ?? [:]
            let lines = got[decision.messageID]?.components(separatedBy: "\n") ?? []
            isVerifiedRescue = MailKitIncomingEvent.isSenderAuthenticated(authResults: lines, senderRaw: event.senderRaw,
                                                                          trustedAuthservIDs: Set(authservIDs[decision.accountName] ?? []))
        }

        if isVerifiedRescue {
            decisions[idx].destinationFolder = serverJunk
            if mailBridge.isMailRunning() {
                do {
                    try await mailBridge.moveMessage(
                        messageID: decision.messageID,
                        accountName: decision.accountName,
                        fromMailbox: serverJunk,
                        toMailbox: "INBOX",
                        scanWindow: 100,
                        timeoutSeconds: 25
                    )
                    if let liveIdx = decisions.firstIndex(where: { $0.id == decision.id }) {
                        decisions[liveIdx].status = .undone
                        decisions[liveIdx].reason = "Rescued from \(serverJunk) to Inbox (Always Allow)"
                        decisions[liveIdx].restoreAttempts = nil
                        decisions[liveIdx].restoreFirstTry = nil
                    }
                    persistState()
                    store.appendLog("RESCUE [\(decision.accountTag)] \(decision.logRef) \(serverJunk) -> INBOX (Always Allow)")
                    statusLine = "Rescued 1 from \(serverJunk) (\(decision.accountTag))"
                    return
                } catch {
                    store.appendLog("ERROR rescue [\(decision.accountTag)] \(decision.logRef): \(error.localizedDescription)")
                }
            }
            if let liveIdx = decisions.firstIndex(where: { $0.id == decision.id }) {
                decisions[liveIdx].status = .undone
                decisions[liveIdx].reason = "Rescuing from \(serverJunk) (retrying…)"
                decisions[liveIdx].restoreAttempts = 1
                decisions[liveIdx].restoreFirstTry = Date()
            }
            persistState()
            store.appendLog("RESCUE-DEFER [\(decision.accountTag)] \(decision.logRef) \(serverJunk) -> INBOX")
        } else {
            decisions[idx].destinationFolder = serverJunk
            let prefix = anyAllowMatch
                ? "In \(serverJunk) (server filter) · Always Allow sender, not verified · "
                : "In \(serverJunk) (server filter) · "
            if !decisions[idx].reason.hasPrefix(prefix) {
                decisions[idx].reason = prefix + decisions[idx].reason
            }
            if anyAllowMatch {
                store.appendLog("RESCUE-SKIP [\(decision.accountTag)] \(decision.logRef) left in \(serverJunk): \(exactAddressAllowed ? "not authenticated" : "domain-only Always Allow")")
            }
            schedulePersistState()
        }
    }

    private func recordSubscriptionIfPresent(event: MailKitIncomingEvent, decision: FilterDecision) {
        guard let unsub = event.unsubscribeInfo else { return }
        let email = decision.senderEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !email.isEmpty else { return }
        let wasFiltered = decision.status.isFilteredOrWouldMove

        if let idx = subscriptions.firstIndex(where: { $0.senderEmail.caseInsensitiveCompare(email) == .orderedSame }) {
            var rec = subscriptions[idx]
            rec.senderName = decision.senderName.isEmpty ? rec.senderName : decision.senderName
            rec.accountTag = decision.accountTag
            rec.unsubscribe = unsub
            rec.seenCount += 1
            if wasFiltered { rec.filteredCount += 1 }
            rec.lastSeenAt = max(rec.lastSeenAt, event.receivedAt)

            if rec.status == .unsubscribed,
               let lastUnsub = rec.lastUnsubscribedAt,
               event.receivedAt.timeIntervalSince(lastUnsub) >= Engine.unsubscribeGraceSeconds {
                rec.emailsAfterUnsubscribe += 1
                if rec.unsubscribeAttempts <= 1 {
                    rec.status = .returnedAfterFirstTry
                } else {
                    // 1.5.22 (U1, mockup B approved 2026-12-05): flag only. The user chooses
                    // "Always Filter this sender" on the Ignoring tab; nothing is filtered automatically.
                    rec.status = .ignoresUnsubscribe
                    store.appendLog("UNSUB [\(decision.accountTag)] \(email) ignored 2nd unsubscribe -> listed under Ignoring")
                }
            }
            subscriptions[idx] = rec
        } else {
            subscriptions.insert(
                SubscriptionRecord(
                    senderEmail: email,
                    senderName: decision.senderName.isEmpty ? email : decision.senderName,
                    accountTag: decision.accountTag,
                    unsubscribe: unsub,
                    seenCount: 1,
                    filteredCount: wasFiltered ? 1 : 0,
                    lastSeenAt: event.receivedAt
                ),
                at: 0
            )
            if subscriptions.count > 500 {
                subscriptions = Array(subscriptions.prefix(500))
            }
        }
        schedulePersistState()
    }

    @discardableResult
    public func unsubscribeSender(_ senderEmail: String) async -> URL? {
        let clean = senderEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = subscriptions.firstIndex(where: { $0.senderEmail.caseInsensitiveCompare(clean) == .orderedSame }) else {
            return nil
        }
        let info = subscriptions[idx].unsubscribe
        let result = await UnsubscribeSupport.performUnsubscribe(info)

        subscriptions[idx].unsubscribeAttempts += 1
        subscriptions[idx].lastUnsubscribedAt = Date()
        subscriptions[idx].status = .unsubscribed
        let attempts = subscriptions[idx].unsubscribeAttempts
        persistState()
        store.appendLog("UNSUB \(clean) attempt=\(attempts) result=\(result == .oneClickSent ? "one-click" : "url")")

        if case .openURL(let url) = result {
            statusLine = "Opened opt-out page for \(subscriptions[idx].senderName)"
            return url
        }
        statusLine = "Unsubscribed from \(subscriptions[idx].senderName)"
        return nil
    }
}
