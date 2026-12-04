import Foundation
import Testing
@testable import MailFilterCore
@testable import MailFilterEngine

final class FakeBridge: MailBridging, @unchecked Sendable {
    private let lock = NSLock()
    var batchCalls = 0
    var moveCalls = 0
    var batchError: Error?
    var batchReturnsEmpty = false
    var batchReturnCountCap: Int?
    var moveError: Error?

    func isMailRunning() -> Bool { true }
    func discoverAccounts() async throws -> [AccountConfig] { [] }
    func fetchRecentInboxHeaders(accountName: String, maxCount: Int, maxAgeHours: Int, skipIDs: [String]) async throws -> [IncomingMessage] { [] }
    func fetchMessageSnippetResult(messageID: String, accountName: String) async -> MailBridge.SnippetResult { .notFound }
    func moveMessage(messageID: String, accountName: String, fromMailbox: String, toMailbox: String, scanWindow: Int, timeoutSeconds: Int) async throws {
        lock.lock(); moveCalls += 1; let err = moveError; lock.unlock()
        if let err { throw err }
    }
    func moveMessagesBatch(messageIDs: [String], accountName: String, fromMailbox: String, toMailbox: String, maxMoves: Int, scanWindow: Int, timeoutSeconds: Int) async throws -> [String] {
        lock.lock(); batchCalls += 1; let err = batchError; let empty = batchReturnsEmpty; let cap = batchReturnCountCap; lock.unlock()
        if let err { throw err }
        if empty { return [] }
        let limit = cap.map { min($0, maxMoves) } ?? maxMoves
        return Array(messageIDs.prefix(limit))
    }
    func openMessage(messageID: String, accountName: String, mailboxName: String) async throws {}
    func fetchSentRecipients(limit: Int) async throws -> [String] { [] }
}

struct FakeClassifier: Classifying {
    func classify(message: IncomingMessage, settings: FilterSettings) async throws -> ClassificationResult {
        ClassificationResult(shouldFilter: false, matchedRule: nil, reason: "Direct message", confidence: 90, engineUsed: "Apple Intelligence")
    }
}

private func tempDir(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
}

private func sampleRow(_ id: String, status: DecisionStatus = .wouldMove, attempts: Int? = nil, first: Date? = nil) -> FilterDecision {
    FilterDecision(
        messageID: id, accountName: "Personal", accountTag: "Personal",
        senderName: "Shop", senderEmail: "promo\(id)@shop.example", subject: "Sale \(id)",
        receivedAt: Date(), status: status, matchedRule: "Promos", reason: "Promo",
        confidence: 90, destinationFolder: "Junk",
        autoMoveAttempts: attempts, autoMoveFirstTry: first
    )
}

@Suite("MailFilterCore Tests")
struct MailFilterCoreTests {
    @Test("SenderParser handles display name + email and bare email")
    func parseSenderFormats() {
        let a = SenderParser.parse("Alex Chen <Sales@CloudVendor.Example>")
        #expect(a.name == "Alex Chen")
        #expect(a.email == "sales@cloudvendor.example")

        let b = SenderParser.parse("noreply@example.com")
        #expect(b.name == "noreply@example.com")
        #expect(b.email == "noreply@example.com")
    }

    @Test("PromptBuilder respects replied threads, allowlist, known correspondents, and 2-click filter threshold")
    func bypassAndAutoFilterRules() {
        var settings = FilterSettings()
        settings.alwaysAllow = ["@company.example"]
        settings.knownSenders = ["colleague@partner.example"]
        settings.trainedExamples = [
            TrainedExample(sender: "friend@example.org", subject: "Lunch", verdict: .keep),
        ]

        let replied = IncomingMessage(
            messageID: "1", accountName: "Work", senderRaw: "Vendor <sales@vendor.example>",
            senderName: "Vendor", senderEmail: "sales@vendor.example", subject: "Re: Quote",
            snippet: "Thanks", receivedAt: Date(), wasRepliedTo: true
        )
        #expect(PromptBuilder.shouldBypass(message: replied, settings: settings) == "Replied thread protected")

        let domainAllow = IncomingMessage(
            messageID: "2", accountName: "Work", senderRaw: "Team <team@company.example>",
            senderName: "Team", senderEmail: "team@company.example", subject: "Update",
            snippet: "Details", receivedAt: Date(), wasRepliedTo: false
        )
        #expect(PromptBuilder.shouldBypass(message: domainAllow, settings: settings) != nil)

        let known = IncomingMessage(
            messageID: "3", accountName: "Work", senderRaw: "Colleague <colleague@partner.example>",
            senderName: "Colleague", senderEmail: "colleague@partner.example", subject: "Project",
            snippet: "", receivedAt: Date(), wasRepliedTo: false
        )
        #expect(PromptBuilder.shouldBypass(message: known, settings: settings) == "Known correspondent")

        settings.trainedExamples.insert(TrainedExample(sender: "promo@shop.example", subject: "Sale", verdict: .filter), at: 0)
        let promo = IncomingMessage(
            messageID: "4", accountName: "Personal", senderRaw: "Shop <promo@shop.example>",
            senderName: "Shop", senderEmail: "promo@shop.example", subject: "Another sale",
            snippet: "", receivedAt: Date(), wasRepliedTo: false
        )
        #expect(PromptBuilder.shouldAutoFilter(message: promo, settings: settings) == nil)

        settings.trainedExamples.insert(TrainedExample(sender: "promo@shop.example", subject: "Sale 2", verdict: .filter), at: 0)
        #expect(PromptBuilder.shouldAutoFilter(message: promo, settings: settings) == "Trained Filter sender (2×)")

        var orderMsg = promo
        orderMsg.subject = "Your order #123 has shipped"
        #expect(PromptBuilder.shouldAutoFilter(message: orderMsg, settings: settings) == nil)
    }

    @Test("Nuanced domains never blanket auto-filter and balance example retrieval")
    func nuancedDomainsAndBalancedExamples() {
        var settings = FilterSettings()
        settings.nuancedDomains = ["@company.example"]
        settings.trainedExamples = [
            TrainedExample(sender: "alerts@company.example", subject: "Newsletter", verdict: .filter),
            TrainedExample(sender: "alerts@company.example", subject: "Digest", verdict: .filter),
        ]
        let msg = IncomingMessage(
            messageID: "n1", accountName: "Work", senderRaw: "Alerts <alerts@company.example>",
            senderName: "Alerts", senderEmail: "alerts@company.example", subject: "Support ticket #42",
            snippet: "Please review this help request", receivedAt: Date(), wasRepliedTo: false
        )
        #expect(PromptBuilder.isNuancedDomain(msg.senderEmail, domains: settings.nuancedDomains))
        #expect(PromptBuilder.shouldAutoFilter(message: msg, settings: settings) == nil)

        var examples: [TrainedExample] = []
        for i in 1...12 { examples.append(TrainedExample(sender: "spam\(i)@gmail.com", subject: "Deal \(i)", verdict: .filter)) }
        for i in 1...6 { examples.append(TrainedExample(sender: "pal\(i)@other.example", subject: "Lunch \(i)", verdict: .keep)) }
        let picked = PromptBuilder.selectRelevantExamples(trainedExamples: examples, forSender: "friend@gmail.com", subject: "Hello", maxGeneral: 10)
        #expect(picked.filter { $0.verdict == .filter }.count == 5)
        #expect(picked.filter { $0.verdict == .keep }.count == 5)
    }

    @Test("AIClassifier.finalize enforces enabled rule match and confidence floor")
    func finalizeValidation() {
        let rules = [FilterRule(title: "Marketing promos", details: "Promos", enabled: true)]
        #expect(AIClassifier.finalize(shouldFilter: true, matchedRule: "", reason: "Promo", confidence: 95, rules: rules, engine: "Apple Intelligence").shouldFilter == false)
        #expect(AIClassifier.finalize(shouldFilter: true, matchedRule: "Marketing promos", reason: "Maybe", confidence: 65, rules: rules, engine: "Apple Intelligence").shouldFilter == false)
        #expect(AIClassifier.finalize(shouldFilter: true, matchedRule: "Marketing promos", reason: "Sale", confidence: 92, rules: rules, engine: "Apple Intelligence").shouldFilter == true)
    }

    @Test("Ollama cloud model names are refused and RunLog writes 2 lines")
    func ollamaAndRunLog() throws {
        #expect(AIClassifier.isObviouslyRemoteName("gpt-oss:120b-cloud"))
        #expect(!AIClassifier.isObviouslyRemoteName("llama3.2"))

        let store = FilterStore(baseDirectory: tempDir("mf-runlog"))
        let run = RunLog("scan test", store: store)
        run.finish("ok")
        run.finish("again")
        store.flushLogsForTesting()
        let log = try String(contentsOf: store.logURL, encoding: .utf8)
        #expect(log.components(separatedBy: "RUN   scan test").count - 1 == 2)
    }

    @Test("All MailBridge AppleScript templates compile cleanly")
    func appleScriptsCompileCleanly() {
        let scripts: [(String, String)] = [
            ("discoverAccounts", MailBridge.discoverAccountsScript()),
            ("fetchRecentInboxHeaders", MailBridge.fetchRecentInboxHeadersScript(accountName: "Work", maxCount: 50)),
            ("fetchMessageSnippet", MailBridge.fetchMessageSnippetScript(messageID: "id-1", accountName: "Personal")),
            ("fetchMessageSnippets", MailBridge.fetchMessageSnippetsScript(messageIDs: ["id-1", "id-2"], accountName: "Personal")),
            ("moveMessage", MailBridge.moveMessageScript(messageID: "id-1", accountName: "Personal", fromMailbox: "INBOX", toMailbox: "Filtered", timeoutSeconds: 30)),
            ("moveMessagesBatch", MailBridge.moveMessagesBatchScript(messageIDs: ["id-1", "id-2"], accountName: "Personal", fromMailbox: "INBOX", toMailbox: "Filtered", maxMoves: 25)),
            ("openMessage", MailBridge.openMessageScript(messageID: "id-1", accountName: "Personal", mailboxName: "INBOX")),
        ]
        for (name, source) in scripts {
            var err: NSDictionary?
            let ok = NSAppleScript(source: source)?.compileAndReturnError(&err) ?? false
            #expect(ok, "\(name): \(err?.description ?? "")")
        }
    }
}

@MainActor
@Suite("MailFilter Engine Tests")
struct EngineTests {
    @Test("Dry-run backlog is never auto-moved; Move Flagged moves it")
    func dryRunBacklogNotAutoMoved() async {
        let bridge = FakeBridge()
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-b1")), mailBridge: bridge, classifier: FakeClassifier())
        engine.decisions = (1...10).map { sampleRow("m\($0)") }
        engine.dryRun = false

        await engine.processPendingMoves(manual: false)
        #expect(bridge.batchCalls == 0)

        await engine.applyAndTrainFlagged()
        #expect(bridge.batchCalls >= 1)
        #expect(engine.decisions.allSatisfy { $0.status == .moved })
    }

    @Test("Partial batch return marks missing IDs notFoundInInbox and drops from active queue")
    func partialBatchAndActiveQueue() async {
        let bridge = FakeBridge()
        bridge.batchReturnCountCap = 1
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-partial")), mailBridge: bridge, classifier: FakeClassifier())
        engine.dryRun = false
        engine.decisions = (1...4).map { sampleRow("p\($0)", attempts: 1, first: Date()) }
        await engine.processPendingMoves(manual: false)
        #expect(bridge.batchCalls == 1)
        #expect(engine.decisions[0].status == .moved)
        #expect(engine.decisions.dropFirst().allSatisfy { $0.notFoundInInbox == true && !$0.isActivelyQueued })
    }

    @Test("Failed restore is retried automatically and drop-box drains safely")
    func restoreAndDropBox() async {
        let bridge = FakeBridge()
        bridge.moveError = MailBridgeError.scriptFailed("AppleEvent timed out")
        let dropDir = tempDir("mf-drop")
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-restore")), mailBridge: bridge, classifier: FakeClassifier(), dropBoxDirectory: dropDir)
        engine.accounts = [AccountConfig(id: "Personal", displayName: "Personal", emailHint: "alex@example.com", destinationFolder: "Junk")]
        engine.decisions = [sampleRow("x1", status: .moved)]

        await engine.keepInInbox(engine.decisions[0], alsoAllowSender: true)
        #expect(engine.decisions[0].status == .undone)
        #expect(engine.visibleAlert?.severity == .warning)

        bridge.moveError = nil
        await engine.processPendingRestores()
        #expect(engine.decisions[0].reason == "Restored to Inbox")
        #expect(engine.visibleAlert == nil)

        let event = MailKitIncomingEvent(messageID: "<evt-1@x>", senderRaw: "Friend <friend@example.org>", subject: "Hi", recipientEmails: ["alex@example.com"], receivedAt: Date())
        #expect(MailKitDropBox.writeEvent(event, to: dropDir))
        await engine.drainMailKitDropBox()
        #expect(engine.mailKitTriggerCount == 1)
    }
}
