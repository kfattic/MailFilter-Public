import Foundation
import Testing
@testable import MailFilterCore
@testable import MailFilterEngine

final class FakeBridge143: MailBridging, @unchecked Sendable {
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

struct FakeClassifier143: Classifying {
    func classify(message: IncomingMessage, settings: FilterSettings) async throws -> ClassificationResult {
        ClassificationResult(shouldFilter: false, matchedRule: nil, reason: "Direct message", confidence: 90, engineUsed: "Apple Intelligence")
    }
}

private func tempDir(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
}

private func row(_ id: String, status: DecisionStatus = .wouldMove, attempts: Int? = nil, first: Date? = nil) -> FilterDecision {
    FilterDecision(
        messageID: id, accountName: "iCloud", accountTag: "iCloud",
        senderName: "Promo", senderEmail: "promo\(id)@shop.example", subject: "Sale \(id)",
        receivedAt: Date(), status: status, matchedRule: "Promos", reason: "Promo",
        confidence: 90, destinationFolder: "Junk",
        autoMoveAttempts: attempts, autoMoveFirstTry: first
    )
}

@MainActor
@Suite("MailFilter 1.4.3 Engine + hardening")
struct EngineTests143 {
    @Test("B1: dry-run backlog is never auto-moved; Move Flagged moves it")
    func dryRunBacklogNotAutoMoved() async {
        let bridge = FakeBridge143()
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-b1")), mailBridge: bridge, classifier: FakeClassifier143())
        engine.decisions = (1...20).map { row("m\($0)") }
        engine.dryRun = false

        #expect(engine.autoRetryCandidates().isEmpty)
        await engine.processPendingMoves(manual: false)
        #expect(bridge.batchCalls == 0)
        #expect(engine.decisions.allSatisfy { $0.status == .wouldMove })

        await engine.applyAndTrainFlagged()
        #expect(bridge.batchCalls >= 1)
        #expect(engine.decisions.allSatisfy { $0.status == .moved })
    }

    @Test("B1: AI-kept rows from a filtered sender are never swept into Move Now")
    func keptRowsNotSwept() {
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-kept")), mailBridge: FakeBridge143(), classifier: FakeClassifier143())
        engine.trainedExamples = [TrainedExample(sender: "promok1@shop.example", subject: "x", verdict: .filter)]
        engine.decisions = [row("k1", status: .kept)]
        #expect(engine.pendingFlaggedDecisions().isEmpty)
    }

    @Test("B1: failed live auto-move retries with a cap; 5 attempts or 6h stops it")
    func retryCap() async {
        let bridge = FakeBridge143()
        bridge.batchError = MailBridgeError.scriptFailed("Mail got an error: AppleEvent timed out.")
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-cap")), mailBridge: bridge, classifier: FakeClassifier143())
        engine.dryRun = false
        engine.decisions = [
            row("r1", attempts: 1, first: Date()),
            row("r2", attempts: 5, first: Date()),
            row("r3", attempts: 1, first: Date().addingTimeInterval(-7 * 3600)),
        ]
        #expect(engine.autoRetryCandidates().map(\.messageID) == ["r1"])

        await engine.processPendingMoves(manual: false)
        #expect(bridge.batchCalls == 1)
        #expect(engine.decisions.first { $0.messageID == "r1" }?.autoMoveAttempts == 2)
        #expect(engine.visibleAlert?.title == "iCloud Mail didn't respond (timed out)")
        #expect(engine.visibleAlert?.severity == .warning)
    }

    @Test("Q4/B1: rows no longer in recent Inbox stop retrying")
    func notFoundStopsRetrying() async {
        let bridge = FakeBridge143()
        bridge.batchReturnsEmpty = true
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-nf")), mailBridge: bridge, classifier: FakeClassifier143())
        engine.dryRun = false
        engine.decisions = [row("gone", attempts: 1, first: Date())]
        await engine.processPendingMoves(manual: false)
        #expect(engine.decisions[0].notFoundInInbox == true)
        #expect(engine.autoRetryCandidates().isEmpty)
        #expect(engine.pendingFlaggedDecisions().isEmpty)
    }

    @Test("Partial batch return marks missing IDs notFoundInInbox in 1 call")
    func partialBatchMarksMissingDone() async {
        let bridge = FakeBridge143()
        bridge.batchReturnCountCap = 1
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-partial")), mailBridge: bridge, classifier: FakeClassifier143())
        engine.dryRun = false
        engine.decisions = (1...5).map { row("p\($0)", attempts: 1, first: Date()) }
        await engine.processPendingMoves(manual: false)
        #expect(bridge.batchCalls == 1)
        #expect(engine.decisions[0].status == .moved)
        #expect(engine.decisions.dropFirst().allSatisfy { $0.notFoundInInbox == true })
        #expect(engine.autoRetryCandidates().isEmpty)
    }

    @Test("H1: failed restore is retried automatically")
    func restoreRetry() async {
        let bridge = FakeBridge143()
        bridge.moveError = MailBridgeError.scriptFailed("AppleEvent timed out")
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-restore")), mailBridge: bridge, classifier: FakeClassifier143())
        engine.decisions = [row("x1", status: .moved)]
        await engine.keepInInbox(engine.decisions[0], alsoAllowSender: true)
        #expect(engine.decisions[0].status == .undone)
        #expect(engine.decisions[0].restoreAttempts == 1)
        #expect(engine.pendingRestoreCandidates().count == 1)

        bridge.moveError = nil
        await engine.processPendingRestores()
        #expect(engine.decisions[0].reason == "Restored to Inbox")
        #expect(engine.pendingRestoreCandidates().isEmpty)
        #expect(engine.visibleAlert == nil)
    }

    @Test("QA3: Always Filter adds one training example and an explicit sender entry")
    func alwaysFilterSingleExample() async {
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-af")), mailBridge: FakeBridge143(), classifier: FakeClassifier143())
        engine.decisions = [row("a1", status: .kept)]
        await engine.saveSenderBehavior(decision: engine.decisions[0], mode: .alwaysFilter, noteText: "")
        #expect(engine.trainedExamples.count == 1)
        #expect(engine.alwaysFilterSenders == ["promoa1@shop.example"])
        #expect(engine.behaviorMode(for: "promoa1@shop.example") == .alwaysFilter)
    }

    @Test("#06: Engine drains App Group drop-box and ignores notification payloads")
    func dropBoxDrain() async {
        let dir = tempDir("mf-drop")
        let engine = Engine(store: FilterStore(baseDirectory: tempDir("mf-drop-store")), mailBridge: FakeBridge143(), classifier: FakeClassifier143(), dropBoxDirectory: dir)
        engine.accounts = [AccountConfig(id: "iCloud", displayName: "iCloud", emailHint: "me@example.com", destinationFolder: "Junk")]
        let event = MailKitIncomingEvent(messageID: "<evt-1@x>", senderRaw: "Friend <friend@example.org>", subject: "Hi", recipientEmails: ["me@example.com"], receivedAt: Date())
        #expect(MailKitDropBox.writeEvent(event, to: dir))
        await engine.drainMailKitDropBox()
        #expect(engine.mailKitTriggerCount == 1)
        #expect(engine.decisions.first?.messageID == "evt-1@x")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        #expect(left.isEmpty)
    }
}

@Suite("MailFilter 1.4.3 core hardening")
struct CoreHardeningTests143 {
    @Test("H4: no domain bonus for freemail/university and FILTER/KEEP examples balanced")
    func balancedExamples() {
        var examples: [TrainedExample] = []
        for i in 1...12 { examples.append(TrainedExample(sender: "spam\(i)@gmail.com", subject: "Deal \(i)", verdict: .filter)) }
        for i in 1...6 { examples.append(TrainedExample(sender: "pal\(i)@other.example", subject: "Lunch \(i)", verdict: .keep)) }
        let picked = PromptBuilder.selectRelevantExamples(trainedExamples: examples, forSender: "friend@gmail.com", subject: "Hello", maxGeneral: 10)
        #expect(picked.filter { $0.verdict == .filter }.count == 5)
        #expect(picked.filter { $0.verdict == .keep }.count == 5)
    }

    @Test("H3: bulk-subdomain rule spares transactional mail; no institution-specific wording")
    func bulkRuleWording() {
        let text = PromptBuilder.buildInstructions(rules: FilterRule.defaults, trainedExamples: [])
        #expect(!text.contains("excluding *."))
        #expect(text.contains("unless it is a security alert, receipt"))
    }

    @Test("QA3 + #04: always-filter list and known correspondents")
    func alwaysFilterAndKnown() {
        var s = FilterSettings()
        s.alwaysFilterSenders = ["deals@shop.example"]
        s.knownSenders = ["colleague@partner.example"]
        let promo = IncomingMessage(messageID: "1", accountName: "iCloud", senderRaw: "", senderName: "Shop", senderEmail: "deals@shop.example", subject: "Big sale", snippet: "", receivedAt: Date(), wasRepliedTo: false)
        #expect(PromptBuilder.shouldAutoFilter(message: promo, settings: s) == "Always Filter sender")
        var receipt = promo
        receipt.subject = "Your order #55 receipt"
        #expect(PromptBuilder.shouldAutoFilter(message: receipt, settings: s) == nil)

        let known = IncomingMessage(messageID: "2", accountName: "Exchange", senderRaw: "", senderName: "C", senderEmail: "colleague@partner.example", subject: "Quote", snippet: "", receivedAt: Date(), wasRepliedTo: false)
        #expect(PromptBuilder.shouldBypass(message: known, settings: s) == "Known correspondent")
        s.protectRepliedThreads = false
        #expect(PromptBuilder.shouldBypass(message: known, settings: s) == nil)
    }

    @Test("#04: knownSenders is never persisted to state.json")
    func knownSendersNotPersisted() throws {
        var s = FilterSettings()
        s.knownSenders = ["secret@example.org"]
        let data = try JSONEncoder().encode(s)
        let text = String(data: data, encoding: .utf8) ?? ""
        #expect(!text.contains("secret@example.org"))
        #expect(text.contains("alwaysFilterSenders"))
    }

    @Test("#07: cloud Ollama model names are refused")
    func ollamaGuard() {
        #expect(AIClassifier.isObviouslyRemoteName("gpt-oss:120b-cloud"))
        #expect(!AIClassifier.isObviouslyRemoteName("llama3.2"))
    }

    @Test("#09: RunLog writes exactly two lines")
    func runLogTwoLines() throws {
        let dir = tempDir("mf-runlog")
        let store = FilterStore(baseDirectory: dir)
        let run = RunLog("scan test", store: store)
        run.finish("ok")
        run.finish("again")
        store.flushLogsForTesting()
        let log = try String(contentsOf: store.logURL, encoding: .utf8)
        #expect(log.components(separatedBy: "RUN   scan test").count - 1 == 2)
        #expect(log.contains("finished"))
        #expect(!log.contains("again"))
    }

    @Test("Option A: errors translate to plain English")
    func friendlyAlerts() {
        let t = AppAlert.friendly(accountTag: "Work", rawError: "Mail got an error: AppleEvent timed out.")
        #expect(t.title == "Work Mail didn't respond (timed out)")
        #expect(t.severity == .warning)
        #expect(t.technicalDetail.contains("AppleEvent"))
        let c = AppAlert.friendly(accountTag: nil, rawError: "Mail.app is not running")
        #expect(c.severity == .critical)
        #expect(c.canOpenMail)
    }

    @Test("1.4.5: notFoundInInbox rows drop out of isActivelyQueued")
    func activelyQueuedExcludesCleared() {
        var d = row("q1", status: .wouldMove)
        #expect(d.isActivelyQueued == true)
        d.notFoundInInbox = true
        #expect(d.isActivelyQueued == false)
    }

    @Test("New AppleScripts compile")
    func newScriptsCompile() {
        for (name, src) in [
            ("sentRecipients", MailBridge.sentRecipientsScript(limit: 300)),
            ("restoreMove30", MailBridge.moveMessageScript(messageID: "id-1", accountName: "iCloud", fromMailbox: "Junk", toMailbox: "INBOX", timeoutSeconds: 30)),
        ] {
            var err: NSDictionary?
            let ok = NSAppleScript(source: src)?.compileAndReturnError(&err) ?? false
            #expect(ok, "\(name): \(err?.description ?? "")")
        }
        #expect(MailBridge.moveMessageScript(messageID: "a", accountName: "b", fromMailbox: "c", toMailbox: "d", timeoutSeconds: 30).contains("with timeout of 30 seconds"))
    }
}
