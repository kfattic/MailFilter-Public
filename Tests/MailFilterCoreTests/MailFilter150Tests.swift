import Foundation
import Testing
@testable import MailFilterCore
@testable import MailFilterEngine

final class RecordingBridge150: MailBridging, @unchecked Sendable {
    private let lock = NSLock()
    var snippetCalls = 0
    var moveCalls = 0
    var batchCalls = 0
    var batchSnippetCalls = 0
    var batchSnippetIDs: [String] = []
    var headersToReturn: [IncomingMessage] = []

    func isMailRunning() -> Bool { true }
    func discoverAccounts() async throws -> [AccountConfig] { [] }
    func fetchRecentInboxHeaders(accountName: String, maxCount: Int, maxAgeHours: Int, skipIDs: [String]) async throws -> [IncomingMessage] {
        headersToReturn
    }
    func fetchMessageSnippetResult(messageID: String, accountName: String) async -> MailBridge.SnippetResult {
        lock.lock(); snippetCalls += 1; lock.unlock()
        return .text("Fetched from Mail")
    }
    func fetchMessageSnippets(messageIDs: [String], accountName: String) async throws -> [String: String] {
        lock.lock(); batchSnippetCalls += 1; batchSnippetIDs = messageIDs; lock.unlock()
        return Dictionary(uniqueKeysWithValues: messageIDs.map { ($0, "Batch body for \($0)") })
    }
    var moveTargets: [String] = []   // "id:from->to"
    func moveMessage(messageID: String, accountName: String, fromMailbox: String, toMailbox: String, scanWindow: Int, timeoutSeconds: Int) async throws {
        lock.lock(); moveCalls += 1; moveTargets.append("\(messageID):\(fromMailbox)->\(toMailbox)"); lock.unlock()
    }
    func moveMessagesBatch(messageIDs: [String], accountName: String, fromMailbox: String, toMailbox: String, maxMoves: Int, scanWindow: Int, timeoutSeconds: Int) async throws -> [String] {
        lock.lock(); batchCalls += 1; lock.unlock()
        return messageIDs
    }
    func openMessage(messageID: String, accountName: String, mailboxName: String) async throws {}
    func fetchSentRecipients(limit: Int) async throws -> [String] { [] }
    // 1.5.15 Junk check
    var junkToReturn: [IncomingMessage] = []
    var authByID: [String: String] = [:]
    func fetchAuthenticationResults(messageIDs: [String], accountName: String, mailboxName: String) async throws -> [String: String] {
        authByID.filter { messageIDs.contains($0.key) }
    }
    var junkFetches: [(String, Date)] = []
    var movesFrom: [(String, String, String)] = []
    func fetchRecentHeaders(accountName: String, mailboxName: String, maxCount: Int, since: Date) async throws -> [IncomingMessage] {
        if mailboxName == "INBOX" { return [] } // 1.5.21 authserv-id learning sample; this fake only models Junk.
        lock.lock(); junkFetches.append((mailboxName, since)); lock.unlock()
        return junkToReturn.filter { $0.accountName == accountName && $0.receivedAt >= since }
    }
    func fetchMessageSnippets(messageIDs: [String], accountName: String, mailboxName: String) async throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: messageIDs.map { ($0, "Junk body for \($0)") })
    }
}

final class PrewarmCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
    func bump() { lock.lock(); _count += 1; lock.unlock() }
}

struct RecordingClassifier150: Classifying {
    var prewarms: PrewarmCounter? = nil
    func prewarm(settings: FilterSettings) { prewarms?.bump() }
    func classify(message: IncomingMessage, settings: FilterSettings) async throws -> ClassificationResult {
        if let bypass = PromptBuilder.shouldBypass(message: message, settings: settings) {
            return ClassificationResult(shouldFilter: false, matchedRule: nil, reason: bypass, confidence: 100, engineUsed: "Rule Bypass")
        }
        if let auto = PromptBuilder.shouldAutoFilter(message: message, settings: settings) {
            return ClassificationResult(shouldFilter: true, matchedRule: "Trained Filter", reason: auto, confidence: 100, engineUsed: "Trained Rule")
        }
        return ClassificationResult(shouldFilter: false, matchedRule: nil, reason: "Kept: \(message.snippet)", confidence: 90, engineUsed: "Apple Intelligence")
    }
}

/// 1.5.23 test: the AI (with the Smart Note) says filter.
struct NoteFilterClassifier: Classifying {
    func prewarm(settings: FilterSettings) {}
    func classify(message: IncomingMessage, settings: FilterSettings) async throws -> ClassificationResult {
        ClassificationResult(shouldFilter: true, matchedRule: "Smart Note", reason: "Note: not wanted", confidence: 92, engineUsed: "AI + Note")
    }
}

private func tempDir150(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
}

@Suite("MailFilter 1.5.0 Native MailKit + RFC822")
struct MailFilter150Tests {
    @Test("RFC822Snippet extracts plain text")
    func rfc822PlainText() {
        let raw = "From: a@example.com\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nHello world!\r\nSecond line."
        let out = RFC822Snippet.extract(from: Data(raw.utf8))
        #expect(out == "Hello world! Second line.")
    }

    @Test("RFC822Snippet decodes quoted-printable and base64")
    func rfc822Encodings() {
        let qp = "Content-Type: text/plain\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\nSave=2025=25=\r\ntoday!"
        #expect(RFC822Snippet.extract(from: Data(qp.utf8)) == "Save 25%today!")

        let b64Body = Data("Base64 promo deal".utf8).base64EncodedString()
        let b64 = "Content-Type: text/plain\r\nContent-Transfer-Encoding: base64\r\n\r\n\(b64Body)"
        #expect(RFC822Snippet.extract(from: Data(b64.utf8)) == "Base64 promo deal")
    }

    @Test("RFC822Snippet prefers text/plain in multipart/alternative and falls back to stripped HTML")
    func rfc822MultipartAndHTML() {
        let multi = """
        Content-Type: multipart/alternative; boundary="b123"\r\n\r\n--b123\r\nContent-Type: text/plain\r\n\r\nPlain part wins\r\n--b123\r\nContent-Type: text/html\r\n\r\n<html><body>HTML part</body></html>\r\n--b123--\r\n
        """
        #expect(RFC822Snippet.extract(from: Data(multi.utf8)) == "Plain part wins")

        let htmlOnly = "Content-Type: text/html\r\n\r\n<style>p{color:red}</style><script>alert(1)</script><p>Big&nbsp;Sale &amp; More</p>"
        #expect(RFC822Snippet.extract(from: Data(htmlOnly.utf8)) == "Big Sale & More")
    }

    @Test("ExtensionConfig round-trips with knownSenders and 0600 permissions")
    func extensionConfigRoundTrip() throws {
        let container = tempDir150("mf-cfg")
        var settings = FilterSettings()
        settings.dryRun = false
        settings.includeMessageBody = true
        let cfg = ExtensionConfig(settings: settings, knownSenders: ["friend@example.com"])
        #expect(MailKitDropBox.writeConfig(cfg, to: container))

        let url = try #require(MailKitDropBox.configURL(in: container))
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let loaded = try #require(MailKitDropBox.readConfig(from: container))
        #expect(loaded.settings.dryRun == false)
        #expect(loaded.settings.includeMessageBody == true)
        #expect(loaded.resolvedSettings().knownSenderHashes == [MailKitDropBox.hashEmail("friend@example.com")])
    }

    @Test("AccountMatcher.isNativeJunkFolder detects Junk, Junk Email, Spam only")
    func nativeJunkCheck() {
        #expect(AccountMatcher.isNativeJunkFolder("Junk"))
        #expect(AccountMatcher.isNativeJunkFolder("Junk Email"))
        #expect(AccountMatcher.isNativeJunkFolder("spam"))
        #expect(!AccountMatcher.isNativeJunkFolder("Filtered"))
        #expect(!AccountMatcher.isNativeJunkFolder("INBOX"))
        // 1.5.14: Archive is a native (non-Junk) MailKit move.
        #expect(!AccountMatcher.isNativeJunkFolder("Archive"))
        #expect(AccountMatcher.isNativeArchiveFolder(" archive "))
        #expect(AccountMatcher.nativeMoveKind("Archive") == "archive")
        #expect(AccountMatcher.nativeMoveKind("Junk Email") == "junk")
        #expect(AccountMatcher.nativeMoveKind("Filtered") == nil)
    }

    @MainActor
    @Test("Engine ingests precomputedDecision with zero MailBridge calls")
    func enginePrecomputedDecision() async {
        let bridge = RecordingBridge150()
        let base = tempDir150("mf-pre")
        let dropbox = base.appendingPathComponent("events", isDirectory: true)
        let engine = Engine(
            store: FilterStore(baseDirectory: tempDir150("mf-pre-store")),
            mailBridge: bridge,
            classifier: RecordingClassifier150(),
            dropBoxDirectory: dropbox
        )
        engine.dryRun = false

        let movedDecision = FilterDecision(
            messageID: "native-1",
            accountName: "Personal",
            accountTag: "Personal",
            senderName: "Deals",
            senderEmail: "deals@shop.example",
            subject: "50% off",
            receivedAt: Date(),
            status: .moved,
            matchedRule: "Trained Filter",
            reason: "Always Filter sender",
            confidence: 100,
            destinationFolder: "Junk",
            engineUsed: "Trained Rule (Native)",
            latencyMs: 0
        )
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "native-1",
            senderRaw: "Deals <deals@shop.example>",
            subject: "50% off",
            recipientEmails: ["alex@example.com"],
            receivedAt: Date(),
            precomputedDecision: movedDecision
        ))

        let keptDecision = FilterDecision(
            messageID: "native-2",
            accountName: "Personal",
            accountTag: "Personal",
            senderName: "Sam",
            senderEmail: "sam@example.com",
            subject: "Lunch",
            receivedAt: Date(),
            status: .kept,
            matchedRule: nil,
            reason: "Known correspondent",
            confidence: 100,
            destinationFolder: "Junk",
            engineUsed: "Rule Bypass",
            latencyMs: 0
        )
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "native-2",
            senderRaw: "Sam <sam@example.com>",
            subject: "Lunch",
            recipientEmails: ["alex@example.com"],
            receivedAt: Date(),
            precomputedDecision: keptDecision
        ))

        #expect(engine.decisions.count == 2)
        #expect(engine.decisions.first { $0.messageID == "native-1" }?.status == .moved)
        #expect(engine.decisions.first { $0.messageID == "native-2" }?.status == .kept)
        #expect(bridge.snippetCalls == 0)
        #expect(bridge.moveCalls == 0)
        #expect(bridge.batchCalls == 0)
    }

    @MainActor
    @Test("Engine skips snippet AppleScript when event.snippet is pre-populated")
    func engineSkipsSnippetWhenProvided() async {
        let bridge = RecordingBridge150()
        let engine = Engine(
            store: FilterStore(baseDirectory: tempDir150("mf-snip")),
            mailBridge: bridge,
            classifier: RecordingClassifier150()
        )
        engine.accounts = [AccountConfig(id: "Personal", displayName: "Personal", emailHint: "alex@example.com", enabled: true, destinationFolder: "Filtered", availableFolders: ["Filtered"])]
        engine.includeMessageBody = true

        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "snip-1",
            senderRaw: "Sender <news@example.com>",
            subject: "Weekly",
            recipientEmails: ["alex@example.com"],
            receivedAt: Date(),
            snippet: "Already extracted natively"
        ))

        #expect(bridge.snippetCalls == 0)
        #expect(engine.decisions.first?.reason == "Kept: Already extracted natively")
    }

    @MainActor
    @Test("scanNow skips AppleScript snippet fetch for 0ms deterministic rules")
    func scanNowSkipsSnippetForDeterministicRules() async {
        let bridge = RecordingBridge150()
        bridge.headersToReturn = [
            IncomingMessage(
                messageID: "det-1",
                accountName: "Personal",
                senderRaw: "Spammer <spam@shop.example>",
                senderName: "Spammer",
                senderEmail: "spam@shop.example",
                subject: "Buy now",
                snippet: "",
                receivedAt: Date(),
                wasRepliedTo: false
            ),
            IncomingMessage(
                messageID: "det-2",
                accountName: "Personal",
                senderRaw: "VIP <vip@example.com>",
                senderName: "VIP",
                senderEmail: "vip@example.com",
                subject: "Hello",
                snippet: "",
                receivedAt: Date(),
                wasRepliedTo: false
            ),
        ]
        let engine = Engine(
            store: FilterStore(baseDirectory: tempDir150("mf-det")),
            mailBridge: bridge,
            classifier: RecordingClassifier150()
        )
        engine.accounts = [AccountConfig(id: "Personal", displayName: "Personal", emailHint: "alex@example.com", enabled: true, destinationFolder: "Junk", availableFolders: ["Junk"])]
        engine.includeMessageBody = true
        engine.dryRun = true
        engine.alwaysFilterSenders = ["spam@shop.example"]
        engine.alwaysAllow = ["vip@example.com"]

        await engine.scanNow(manual: true)

        #expect(bridge.snippetCalls == 0)
        #expect(engine.decisions.count == 2)
    }

    @MainActor
    @Test("scanNow batch-fetches needed bodies in one call and prewarms the model once")
    func scanNowBatchSnippetsAndPrewarm() async {
        let bridge = RecordingBridge150()
        bridge.headersToReturn = (1...3).map { i in
            IncomingMessage(
                messageID: "batch-\(i)",
                accountName: "Personal",
                senderRaw: "Shop \(i) <news\(i)@shop.example>",
                senderName: "Shop \(i)",
                senderEmail: "news\(i)@shop.example",
                subject: "Update \(i)",
                snippet: "",
                receivedAt: Date(),
                wasRepliedTo: false
            )
        }
        let prewarms = PrewarmCounter()
        let engine = Engine(
            store: FilterStore(baseDirectory: tempDir150("mf-batch")),
            mailBridge: bridge,
            classifier: RecordingClassifier150(prewarms: prewarms)
        )
        engine.accounts = [AccountConfig(id: "Personal", displayName: "Personal", emailHint: "alex@example.com", enabled: true, destinationFolder: "Junk", availableFolders: ["Junk"])]
        engine.includeMessageBody = true
        engine.ollamaFallbackEnabled = true
        engine.dryRun = true

        await engine.scanNow(manual: true)

        #expect(bridge.batchSnippetCalls == 1)
        #expect(Set(bridge.batchSnippetIDs) == ["batch-1", "batch-2", "batch-3"])
        #expect(bridge.snippetCalls == 0)
        #expect(prewarms.count == (engine.aiAvailable ? 1 : 0))
        #expect(engine.decisions.count == 3)
        #expect(engine.decisions.allSatisfy { $0.reason.hasPrefix("Kept: Batch body for batch-") })
    }

    @Test("1.5.15 Junk check window: since last check minus 1 day, max 30 days; junk folder lookup")
    func junkCheckWindow() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let day = 86_400.0
        #expect(JunkCheck.windowStart(lastCheck: nil, now: now) == now.addingTimeInterval(-30 * day))
        #expect(JunkCheck.windowStart(lastCheck: now.addingTimeInterval(-4 * day), now: now) == now.addingTimeInterval(-5 * day))
        #expect(JunkCheck.windowStart(lastCheck: now.addingTimeInterval(-60 * day), now: now) == now.addingTimeInterval(-30 * day))
        let icloud = AccountConfig(id: "iCloud", displayName: "iCloud", emailHint: "", enabled: true, destinationFolder: "Archive", availableFolders: ["SpamMail", "Archive", "INBOX", "Junk"])
        let work = AccountConfig(id: "Work", displayName: "Work", emailHint: "", enabled: true, destinationFolder: "Junk Email", availableFolders: ["Inbox", "Junk Email"])
        let none = AccountConfig(id: "X", displayName: "X", emailHint: "", enabled: true, destinationFolder: "Filtered", availableFolders: ["INBOX"])
        #expect(JunkCheck.junkFolder(for: icloud) == "Junk")
        #expect(JunkCheck.junkFolder(for: work) == "Junk Email")
        #expect(JunkCheck.junkFolder(for: none) == nil)
    }

    @MainActor
    @Test("1.5.15 Junk check lists wanted mail only, checks each once, skips mail MailFilter filed; Rescue moves to INBOX")
    func junkCheckFindsAndRescues() async {
        let bridge = RecordingBridge150()
        func junkMsg(_ id: String, _ sender: String, daysAgo: Double) -> IncomingMessage {
            IncomingMessage(messageID: id, accountName: "iCloud", senderRaw: sender, senderName: "", senderEmail: sender,
                            subject: "Subject \(id)", snippet: "", receivedAt: Date().addingTimeInterval(-daysAgo * 86_400), wasRepliedTo: false)
        }
        bridge.junkToReturn = [
            junkMsg("j-friend", "friend@example.com", daysAgo: 1),
            junkMsg("j-spam", "spam@junk.example", daysAgo: 2),
            junkMsg("j-ours", "promo@shop.example", daysAgo: 1),
            junkMsg("j-old", "friend@example.com", daysAgo: 45),
        ]
        let engine = Engine(
            store: FilterStore(baseDirectory: tempDir150("mf-junk")),
            mailBridge: bridge,
            classifier: RecordingClassifier150()
        )
        engine.accounts = [AccountConfig(id: "iCloud", displayName: "iCloud", emailHint: "me@icloud.com", enabled: true, destinationFolder: "Archive", availableFolders: ["Archive", "Junk"])]
        engine.ollamaFallbackEnabled = true
        engine.dryRun = false
        engine.alwaysFilterSenders = ["spam@junk.example"]
        engine.decisions = [FilterDecision(messageID: "j-ours", accountName: "iCloud", accountTag: "iCloud", senderName: "", senderEmail: "promo@shop.example",
                                           subject: "Sale", receivedAt: Date(), status: .moved, matchedRule: nil, reason: "promo", confidence: 90,
                                           destinationFolder: "Junk", engineUsed: "AI", latencyMs: 0)]

        await engine.scanNow(manual: true)
        #expect(bridge.junkFetches.first?.0 == "Junk")
        #expect(engine.junkFindings.map(\.messageID) == ["j-friend"])
        #expect(engine.junkLeftAloneCount == 1)

        await engine.scanNow(manual: true)
        #expect(engine.junkFindings.count == 1)
        #expect(bridge.junkFetches.count == 2)
        let secondSince = bridge.junkFetches[1].1
        #expect(secondSince > Date().addingTimeInterval(-2 * 86_400))

        let movesBefore = bridge.moveCalls
        await engine.rescueFromJunk(engine.junkFindings[0])
        #expect(bridge.moveCalls == movesBefore + 1)
        #expect(engine.junkFindings.isEmpty)
        #expect(engine.decisions.contains { $0.messageID == "j-friend" && $0.status == .kept && $0.userOverride == true })
        #expect(engine.trainedExamples.first?.sender == "friend@example.com")
        #expect(engine.trainedExamples.first?.verdict == .keep)
    }

    @Test("S1: keep-only note cannot become the filter reason; filter-intent note can")
    func s1NoteIntentGuardsFinalize() {
        let keepOnly = SenderNote(sender: "colleague@partner.example", note: "Keep schedule updates")
        let filterish = SenderNote(sender: "deals@shop.example", note: "Filter promos, keep receipts")
        let aged = SenderNote(sender: "news@paper.example", note: "Daily paper", retentionDays: 14)
        #expect(!PromptBuilder.noteHasFilterIntent(keepOnly))
        // S1b (1.5.13): negated action words are keep-only.
        #expect(!PromptBuilder.noteHasFilterIntent(SenderNote(sender: "a@b.example", note: "Keep everything from her, never filter or remove")))
        #expect(!PromptBuilder.noteHasFilterIntent(SenderNote(sender: "a@b.example", note: "Do not move these to junk")))
        #expect(PromptBuilder.noteHasFilterIntent(SenderNote(sender: "a@b.example", note: "Keep receipts but filter their promos")))
        #expect(PromptBuilder.noteHasFilterIntent(SenderNote(sender: "a@b.example", note: "filter their promos")))
        #expect(PromptBuilder.noteHasFilterIntent(SenderNote(sender: "a@b.example", note: "I don't need these anymore")))
        #expect(PromptBuilder.noteHasFilterIntent(SenderNote(sender: "a@b.example", note: "This is clearly spam")))
        #expect(!PromptBuilder.noteHasFilterIntent(SenderNote(sender: "a@b.example", note: "It would normally be junk, but this is our local paper, so I actually want to look at it daily.")))
        #expect(PromptBuilder.noteHasFilterIntent(SenderNote(sender: "a@b.example", note: "If this had a statement update I would want it, but something like this, I would consider SPAM...")))
        #expect(PromptBuilder.noteHasFilterIntent(filterish))
        #expect(PromptBuilder.noteHasFilterIntent(aged))
        let kept = AIClassifier.finalize(shouldFilter: true, matchedRule: "none", reason: "Not schedule", confidence: 90,
                                         rules: FilterRule.defaults, engine: "AI + Note", hasCustomNote: PromptBuilder.noteHasFilterIntent(keepOnly))
        #expect(kept.shouldFilter == false)
        let filtered = AIClassifier.finalize(shouldFilter: true, matchedRule: "none", reason: "Promo", confidence: 90,
                                             rules: FilterRule.defaults, engine: "AI + Note", hasCustomNote: PromptBuilder.noteHasFilterIntent(filterish))
        #expect(filtered.shouldFilter == true)
        #expect(filtered.matchedRule == "Custom User Note")
    }

    @Test("R1: Filter after picker migration and explicit age limit")
    func r1RetentionPickerAndClassify() async throws {
        // R1b (1.5.13): pre-1.5.11 notes migrate to Off, never a guessed value.
        #expect(PromptBuilder.migratedRetentionDays(forNoteText: "Keep anything about the 3 day conference; filter older promos") == 0)
        #expect(PromptBuilder.migratedRetentionDays(forNoteText: "I always want emails within the past week or two and older moved to Junk.") == 0)
        #expect(PromptBuilder.effectiveRetentionDays(SenderNote(sender: "a@b.example", note: "x", retentionDays: 0)) == nil)
        #expect(PromptBuilder.effectiveRetentionDays(SenderNote(sender: "a@b.example", note: "x")) == nil)

        var s = FilterSettings()
        s.rules = FilterRule.defaults
        s.senderNotes = [SenderNote(sender: "news@paper.example", note: "Daily paper", retentionDays: 7)]
        let old = IncomingMessage(messageID: "r1-a", accountName: "Personal", senderRaw: "", senderName: "Paper",
                                  senderEmail: "news@paper.example", subject: "Morning edition", snippet: "",
                                  receivedAt: Date().addingTimeInterval(-10 * 86400), wasRepliedTo: false)
        let r = try await AIClassifier().classify(message: old, settings: s)
        #expect(r.shouldFilter == true)
        #expect(r.matchedRule == "Smart Note age limit")
        #expect(PromptBuilder.hasProtectedSubject("Your order receipt #1234"))
    }

    @MainActor
    @Test("R1/1.5.12: age sweep skips user-kept rows and receipts, auto-moves the rest (incl. delivery notices)")
    func r1SweepRespectsUserKeep() async {
        let engine = Engine(
            store: FilterStore(baseDirectory: tempDir150("mf-r1sweep")),
            mailBridge: RecordingBridge150(),
            classifier: RecordingClassifier150()
        )
        engine.dryRun = false
        engine.senderNotes = [SenderNote(sender: "news@paper.example", note: "Daily paper", retentionDays: 7)]
        func row(_ id: String, _ subject: String, userKept: Bool) -> FilterDecision {
            var d = FilterDecision(
                messageID: id, accountName: "Personal", accountTag: "Personal",
                senderName: "Paper", senderEmail: "news@paper.example", subject: subject,
                receivedAt: Date().addingTimeInterval(-10 * 86400), status: .kept, matchedRule: nil, reason: "Kept by AI + note",
                confidence: 90, destinationFolder: "Junk", engineUsed: "AI + Note"
            )
            if userKept { d.userOverride = true; d.reason = "Kept & allowed by you" }
            return d
        }
        engine.decisions = [row("s-auto", "Morning edition", userKept: false),
                            row("s-usps", "USPS® Item Delivered, In/At Mailbox 9400", userKept: false),
                            row("s-user", "Morning edition", userKept: true),
                            row("s-rcpt", "Your subscription receipt", userKept: false)]
        await engine.sweepAgedSmartNoteDecisions()
        let auto = engine.decisions.first { $0.messageID == "s-auto" }
        #expect(auto?.status == .wouldMove)
        #expect(auto?.autoMoveAttempts == 1)
        #expect(auto?.userOverride == nil)
        #expect(engine.decisions.first { $0.messageID == "s-usps" }?.status == .wouldMove)
        #expect(PromptBuilder.hasAgeProtectedSubject("Your order receipt #1234"))
        #expect(PromptBuilder.hasAgeProtectedSubject("Your verification code"))
        #expect(!PromptBuilder.hasAgeProtectedSubject("USPS® Expected Delivery by Friday"))
        #expect(engine.decisions.first { $0.messageID == "s-user" }?.status == .kept)
        #expect(engine.decisions.first { $0.messageID == "s-rcpt" }?.status == .kept)
    }

    @Test("J1: only the topmost Authentication-Results with aligned DMARC/DKIM pass counts")
    func j1AuthenticationResults() {
        let from = "Bank <alerts@bank.example>"
        #expect(MailKitIncomingEvent.isSenderAuthenticated(headers: ["Authentication-Results": ["mx.example; dkim=pass header.d=bank.example; dmarc=pass (p=reject) header.from=bank.example"]], senderRaw: from))
        #expect(MailKitIncomingEvent.isSenderAuthenticated(headers: ["authentication-results": ["mx.example; dkim=pass header.i=@bank.example; dmarc=none"]], senderRaw: from))
        #expect(!MailKitIncomingEvent.isSenderAuthenticated(headers: ["Authentication-Results": ["mx.example; dkim=fail header.d=bank.example; dmarc=fail header.from=bank.example"]], senderRaw: from))
        #expect(!MailKitIncomingEvent.isSenderAuthenticated(headers: ["Authentication-Results": ["mx.example; dkim=pass header.d=evil.example; dmarc=fail header.from=bank.example"]], senderRaw: from))
        #expect(!MailKitIncomingEvent.isSenderAuthenticated(headers: ["Authentication-Results": ["mx.example; dmarc=pass header.from=bank.example.evil"]], senderRaw: from))
        #expect(!MailKitIncomingEvent.isSenderAuthenticated(headers: ["Authentication-Results": ["mx.example; dkim=fail; dmarc=fail", "forged; dmarc=pass header.from=bank.example"]], senderRaw: from))
        #expect(!MailKitIncomingEvent.isSenderAuthenticated(headers: ["Subject": ["Hi"]], senderRaw: from))
        #expect(!MailKitIncomingEvent.isSenderAuthenticated(headers: nil, senderRaw: from))
    }

    @MainActor
    @Test("J1: unverified or domain-only Always Allow is labelled, not rescued")
    func j1UnverifiedNotRescued() async {
        let bridge = RecordingBridge150()
        let engine = Engine(
            store: FilterStore(baseDirectory: tempDir150("mf-j1")),
            mailBridge: bridge,
            classifier: RecordingClassifier150()
        )
        engine.accounts = [AccountConfig(id: "Personal", displayName: "Personal", emailHint: "user@example.com", enabled: true, destinationFolder: "Filtered", availableFolders: ["Filtered", "Junk"])]
        engine.alwaysAllow = ["alerts@bank.example", "shop.example"]
        func kept(_ id: String, _ email: String) -> FilterDecision {
            FilterDecision(messageID: id, accountName: "Personal", accountTag: "Personal", senderName: "X", senderEmail: email,
                           subject: "Hello", receivedAt: Date(), status: .kept, matchedRule: nil, reason: "Always Allow sender (\(email))",
                           confidence: 100, destinationFolder: "Filtered", engineUsed: "Rule Bypass")
        }
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "j1-a", senderRaw: "alerts@bank.example", subject: "Hello", recipientEmails: ["user@example.com"],
            receivedAt: Date(), precomputedDecision: kept("j1-a", "alerts@bank.example"), serverJunkFolder: "Junk", senderAuthenticated: false))
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "j1-b", senderRaw: "promo@shop.example", subject: "Hello", recipientEmails: ["user@example.com"],
            receivedAt: Date(), precomputedDecision: kept("j1-b", "promo@shop.example"), serverJunkFolder: "Junk", senderAuthenticated: true))
        for id in ["j1-a", "j1-b"] {
            let r = engine.decisions.first { $0.messageID == id }
            #expect(r?.status == .kept)
            #expect(r?.destinationFolder == "Junk")
            #expect(r?.reason.hasPrefix("In Junk (server filter) · Always Allow sender, not verified · ") == true)
        }
        #expect(bridge.moveCalls == 0)
    }

    @Test("S1: Smart Note outranks rules but keeps safety lines and never filters 'not mentioned'")
    func smartNotePriorityInInstructions() {
        let note = SenderNote(sender: "newsletters@email.localnews.example", displayName: "Local News", note: "Keep daily local news updates")
        let withNote = PromptBuilder.buildInstructions(rules: FilterRule.defaults, trainedExamples: [], forSender: "newsletters@email.localnews.example", senderNote: note)
        #expect(withNote.hasPrefix("You are an on-device email triage classifier"))
        let roleIdx = withNote.range(of: "You are an on-device")!.lowerBound
        let noteIdx = withNote.range(of: "Custom User Note for THIS sender ONLY")!.lowerBound
        #expect(roleIdx < noteIdx)
        #expect(withNote.contains("Never filter an email just because the note doesn't mention it"))
        #expect(withNote.contains("Special rule for"))
        #expect(!withNote.contains("bulk/newsletter subdomains"))
        #expect(!withNote.contains("HIGHEST PRIORITY"))

        let withoutNote = PromptBuilder.buildInstructions(rules: FilterRule.defaults, trainedExamples: [], forSender: "newsletters@email.localnews.example", senderNote: nil)
        #expect(withoutNote.contains("bulk/newsletter subdomains"))
    }

    @Test("Received date/age and retention Smart Note helpers work")
    func smartNoteDateAgeHelpers() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sevenMinAgo = now.addingTimeInterval(-7 * 60)
        let eighteenDaysAgo = now.addingTimeInterval(-18 * 86400)

        #expect(PromptBuilder.formatReceivedAge(sevenMinAgo, now: now).contains("7 minutes ago"))
        #expect(PromptBuilder.formatReceivedAge(eighteenDaysAgo, now: now).contains("18 days ago"))

        let msg = IncomingMessage(
            messageID: "m1",
            accountName: "Personal",
            senderRaw: "Campus Paper <paper@news.example>",
            senderName: "Campus Paper",
            senderEmail: "paper@news.example",
            subject: "Campus Update",
            snippet: "Story text",
            receivedAt: eighteenDaysAgo,
            wasRepliedTo: false
        )
        let prompt = PromptBuilder.buildUserPrompt(message: msg, now: now)
        #expect(prompt.contains("Received: "))
        #expect(prompt.contains("18 days ago"))

        #expect(PromptBuilder.mentionsRetentionAge("I always want emails within the past week or two and older moved to Junk."))
        #expect(!PromptBuilder.mentionsRetentionAge("Keep all receipts from this vendor."))
        #expect(PromptBuilder.extractRetentionDays("I always want emails within the past week or two and older moved to Junk.") == 14)
        #expect(PromptBuilder.extractRetentionDays("Keep for 7 days") == 7)
        #expect(PromptBuilder.extractRetentionDays("Keep emails from the past month, older to Junk") == 30)
        #expect(PromptBuilder.extractRetentionDays("Keep all receipts from this vendor.") == nil)

        let note = SenderNote(sender: "paper@news.example", displayName: "Campus Paper", note: "Keep within the past week or two")
        let instr = PromptBuilder.buildInstructions(rules: FilterRule.defaults, trainedExamples: [], forSender: "paper@news.example", nuancedDomains: ["news.example"], senderNote: note)
        #expect(!instr.contains("Received age"))  // R1: age limit is the explicit picker now, not prompt text
        #expect(instr.contains("Special rule for Nuanced Domain senders"))  // S1: nuanced guard stays with a note
    }

    @MainActor
    @Test("N1: Filter click in Auto-Move mode moves the message")
    func filterClickMoves() async throws {
        let bridge = RecordingBridge150()
        let engine = Engine(store: FilterStore(baseDirectory: tempDir150("mf-n1")), mailBridge: bridge, classifier: RecordingClassifier150())
        engine.dryRun = false
        engine.decisions = [
            FilterDecision(
                messageID: "f1", accountName: "Personal", accountTag: "Personal",
                senderName: "Promo", senderEmail: "promo@shop.example", subject: "Sale",
                receivedAt: Date(), status: .kept, matchedRule: nil, reason: "Direct",
                confidence: 90, destinationFolder: "Junk"
            )
        ]
        await engine.filterNow(engine.decisions[0])
        #expect(engine.autoRetryCandidates().count == 1)
        #expect(engine.pendingFlaggedDecisions().count == 1)
        try await Task.sleep(for: .seconds(2.2))
        #expect(engine.decisions[0].status == .moved)
    }

    @Test("N3: saveSync runs after saveAsync and preserves newest state")
    func saveSyncOrdering() throws {
        let store = FilterStore(baseDirectory: tempDir150("mf-n3"))
        let oldState = PersistedState(settings: FilterSettings(dryRun: true), decisions: [], seenMessageIDs: ["old"], lastScanDate: nil)
        let newState = PersistedState(settings: FilterSettings(dryRun: false), decisions: [], seenMessageIDs: ["new"], lastScanDate: nil)
        store.saveAsync(oldState)
        store.saveSync(newState)
        #expect(store.load().seenMessageIDs == ["new"])
        #expect(store.load().settings.dryRun == false)
    }

    @MainActor
    @Test("N4: Clearing queued AI rows does not lower AI Insights agreement percent")
    func clearQueuePreservesAgreement() {
        let engine = Engine(store: FilterStore(baseDirectory: tempDir150("mf-n4")), mailBridge: RecordingBridge150(), classifier: RecordingClassifier150())
        engine.decisions = [
            FilterDecision(
                messageID: "q1", accountName: "Personal", accountTag: "Personal",
                senderName: "Promo", senderEmail: "p@shop.example", subject: "Sale",
                receivedAt: Date(), status: .wouldMove, matchedRule: "Promos", reason: "Promo",
                confidence: 90, destinationFolder: "Junk", engineUsed: "Apple Intelligence"
            )
        ]
        #expect(engine.aiAgreementPercent == 100)
        engine.clearPendingQueue()
        #expect(engine.aiAgreementPercent == 100)
    }

    @Test("E1: Heartbeat freshness and clearHeartbeat")
    func heartbeatFreshness() {
        let container = tempDir150("mf-hb")
        let now = Date()
        #expect(MailKitDropBox.isAppAlive(now: now, in: container) == false)
        #expect(MailKitDropBox.writeHeartbeat(now: now, to: container))
        #expect(MailKitDropBox.isAppAlive(now: now.addingTimeInterval(60), in: container) == true)
        #expect(MailKitDropBox.isAppAlive(now: now.addingTimeInterval(3600), in: container) == false)
        MailKitDropBox.clearHeartbeat(in: container)
        #expect(MailKitDropBox.isAppAlive(now: now, in: container) == false)
    }

    @Test("E2: Config hashes contacts (no @ in JSON), bypasses hashed sender, and drains stale events >24h")
    func hashedContactsAndStaleDrain() throws {
        let container = tempDir150("mf-e2")
        let email = "friend@example.com"
        let hash = MailKitDropBox.hashEmail(email)
        let cfg = ExtensionConfig(settings: FilterSettings(), knownSenderHashes: [hash])
        #expect(MailKitDropBox.writeConfig(cfg, to: container))

        let cfgURL = try #require(MailKitDropBox.configURL(in: container))
        let rawCfg = try String(contentsOf: cfgURL, encoding: .utf8)
        #expect(!rawCfg.contains("@"))

        let loaded = try #require(MailKitDropBox.readConfig(from: container))
        let resolved = loaded.resolvedSettings()
        let msg = IncomingMessage(
            messageID: "e2-1", accountName: "Personal", senderRaw: email,
            senderName: "Friend", senderEmail: email, subject: "Hi",
            snippet: "", receivedAt: Date(), wasRepliedTo: false
        )
        #expect(PromptBuilder.shouldBypass(message: msg, settings: resolved) == "Known correspondent")

        let eventsDir = container.appendingPathComponent("events", isDirectory: true)
        #expect(MailKitDropBox.writeEvent(MailKitIncomingEvent(
            messageID: "stale-1", senderRaw: email, subject: "Old", recipientEmails: [], receivedAt: Date()
        ), to: eventsDir))
        let drainedOld = MailKitDropBox.drainEvents(from: eventsDir, maxAge: 60, now: Date().addingTimeInterval(3600))
        #expect(drainedOld.isEmpty)
    }

    @Test("E5: RFC822Snippet handles 10 MB attachment by capping decoded head")
    func rfc822LargeAttachmentCap() {
        let header = "Content-Type: multipart/mixed; boundary=\"mix1\"\r\n\r\n--mix1\r\nContent-Type: text/plain\r\n\r\nImportant short email body.\r\n--mix1\r\nContent-Type: application/octet-stream\r\nContent-Transfer-Encoding: base64\r\n\r\n"
        let bigPad = String(repeating: "A", count: 10 * 1024 * 1024)
        let raw = Data((header + bigPad + "\r\n--mix1--\r\n").utf8)
        let t0 = ContinuousClock.now
        let out = RFC822Snippet.extract(from: raw)
        let elapsed = ContinuousClock.now - t0
        #expect(out == "Important short email body.")
        #expect(elapsed < .milliseconds(500))
    }

    @Test("onKeptNotification fires only for new kept decisions")
    @MainActor
    func keptNotificationHookFiresOnlyForKept() async {
        let dir = tempDir150("mf-notify")
        let engine = Engine(
            store: FilterStore(baseDirectory: dir),
            mailBridge: RecordingBridge150(),
            classifier: RecordingClassifier150()
        )
        engine.accounts = [AccountConfig(id: "Personal", displayName: "Personal", emailHint: "alex@example.com", enabled: true, destinationFolder: "Junk", availableFolders: ["Junk"])]

        var notifiedIDs: [String] = []
        engine.onKeptNotification = { decision in
            notifiedIDs.append(decision.messageID)
        }

        let keptDecision = FilterDecision(
            messageID: "k-1", accountName: "Personal", accountTag: "Personal",
            senderName: "Colleague", senderEmail: "colleague@example.com", subject: "Lunch",
            receivedAt: Date(), status: .kept, matchedRule: nil, reason: "Direct message",
            confidence: 95, destinationFolder: "Junk", engineUsed: "Apple Intelligence"
        )
        let movedDecision = FilterDecision(
            messageID: "m-1", accountName: "Personal", accountTag: "Personal",
            senderName: "Promo", senderEmail: "promo@shop.example", subject: "Sale",
            receivedAt: Date(), status: .moved, matchedRule: "Promos", reason: "Sale promo",
            confidence: 95, destinationFolder: "Junk", engineUsed: "Apple Intelligence (Native)"
        )

        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "k-1", senderRaw: "colleague@example.com", subject: "Lunch",
            recipientEmails: ["alex@example.com"], receivedAt: Date(), precomputedDecision: keptDecision
        ))
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "m-1", senderRaw: "promo@shop.example", subject: "Sale",
            recipientEmails: ["alex@example.com"], receivedAt: Date(), precomputedDecision: movedDecision
        ))

        #expect(notifiedIDs == ["k-1"])
    }

    @Test("FilterSettings excludedContactEmails decodes cleanly and KnownSenders excludes them")
    func contactExclusionsAndAuditorPreScreen() async throws {
        let json = Data(#"{"dryRun":false,"excludedContactEmails":["promo@brand.example"]}"#.utf8)
        let decoded = try JSONDecoder().decode(FilterSettings.self, from: json)
        #expect(decoded.excludedContactEmails == ["promo@brand.example"])

        let ks = KnownSenders()
        await ks.rebuild(sentRecipients: ["friend@example.com", "promo@brand.example"], excludedEmails: ["promo@brand.example"])
        #expect(await ks.contains("friend@example.com"))
        #expect(!(await ks.contains("promo@brand.example")))

        let org = ContactEntry(email: "deals@store.example", displayName: "Store", organization: "Store", isOrganizationCard: true)
        let noreply = ContactEntry(email: "noreply@service.example", displayName: "Service", organization: "", isOrganizationCard: false)
        let human = ContactEntry(email: "jane.doe@example.edu", displayName: "Jane Doe", organization: "", isOrganizationCard: false)
        #expect(ContactAuditor.preScreen(org)?.isSuspect == true)
        #expect(ContactAuditor.preScreen(noreply)?.isSuspect == true)
        #expect(ContactAuditor.preScreen(human)?.isSuspect == false) // 1.5.16: name in address = safe without AI
    }

    @Test("1.5.19 Teach Why: Always Keep / Always Filter save, persist and reopen as the saved choice")
    @MainActor
    func teachWhyBehaviorSavesAndReloads() async {
        let dir = tempDir150("mf-behavior")
        let engine = Engine(store: FilterStore(baseDirectory: dir), mailBridge: RecordingBridge150(), classifier: RecordingClassifier150())
        engine.dryRun = true
        // A domain-wide note must not hide an explicit per-address choice.
        engine.senderNotes = [SenderNote(sender: "@example.edu", displayName: "Example U", note: "keep IT alerts")]
        let d = FilterDecision(messageID: "m-alert", accountName: "Work", accountTag: "Work", senderName: "IT Alerts", senderEmail: "alerts@example.edu",
                               subject: "Access granted", receivedAt: Date(), status: .kept, matchedRule: nil,
                               reason: "IT/security alert", confidence: 95, destinationFolder: "Junk", engineUsed: "AI + Note", latencyMs: 3035)
        var seed = FilterStore(baseDirectory: tempDir150("mf-behavior-seed")).load()
        seed.junkFindings = [d]
        engine.applyLoadedStateForTesting(seed)
        engine.dryRun = true
        engine.senderNotes = [SenderNote(sender: "@example.edu", displayName: "Example U", note: "keep IT alerts")]
        engine.decisions = [d]
        #expect(engine.behaviorMode(for: "alerts@example.edu") == .smartNote)

        await engine.saveSenderBehavior(decision: d, mode: .alwaysKeep, noteText: "")
        #expect(engine.alwaysAllow.contains("alerts@example.edu"))
        #expect(engine.behaviorMode(for: "alerts@example.edu") == .alwaysKeep)
        #expect(Engine.behaviorSavedText(mode: .alwaysKeep, sender: "alerts@example.edu") == "✓ Saved — always keep alerts@example.edu")

        // Saved to disk: a fresh engine on the same store reads Always Keep back.
        engine.flushStateSync()
        let onDisk = FilterStore(baseDirectory: dir).load()
        #expect(onDisk.settings.alwaysAllow.contains("alerts@example.edu"))
        // flushStateSync (quit) must keep the Junk-check state too.
        #expect(onDisk.junkFindings?.map(\.messageID) == ["m-alert"])
        let reopened = Engine(store: FilterStore(baseDirectory: dir), mailBridge: RecordingBridge150(), classifier: RecordingClassifier150())
        reopened.applyLoadedStateForTesting(onDisk)
        #expect(reopened.behaviorMode(for: "alerts@example.edu") == .alwaysKeep)

        await engine.saveSenderBehavior(decision: d, mode: .alwaysFilter, noteText: "")
        #expect(engine.alwaysFilterSenders.contains("alerts@example.edu"))
        #expect(!engine.alwaysAllow.contains("alerts@example.edu"))
        #expect(engine.behaviorMode(for: "alerts@example.edu") == .alwaysFilter)
    }

    @Test("1.5.20 Junk check: only verified rule keeps and confident AI keeps are listed; C1b school addresses")
    @MainActor
    func junkCheckStricterWanted() async {
        func r(_ filter: Bool, _ reason: String, _ conf: Int, _ engine: String, trace: String = "") -> ClassificationResult {
            ClassificationResult(shouldFilter: filter, matchedRule: nil, reason: reason, confidence: conf, engineUsed: engine, traceNote: trace)
        }
        #expect(JunkCheck.verdict(for: r(false, "Kept (on-device model declined)", 50, "Apple Intelligence", trace: "error=guardrail")) == .leave)
        #expect(JunkCheck.verdict(for: r(false, "IT/security alert", 75, "Apple Intelligence")) == .leave)
        #expect(JunkCheck.verdict(for: r(false, "Order shipped", 90, "Apple Intelligence")) == .wanted)
        #expect(JunkCheck.verdict(for: r(false, "Always Allow sender (a@b.example)", 100, "Rule Bypass")) == .needsAuth)
        #expect(JunkCheck.verdict(for: r(false, "Replied thread protected", 100, "Rule Bypass")) == .wanted)
        #expect(JunkCheck.verdict(for: r(true, "promo", 95, "Apple Intelligence")) == .leave)

        let bridge = RecordingBridge150()
        func junkMsg(_ id: String, _ sender: String) -> IncomingMessage {
            IncomingMessage(messageID: id, accountName: "iCloud", senderRaw: sender, senderName: "", senderEmail: sender,
                            subject: "Subject \(id)", snippet: "", receivedAt: Date().addingTimeInterval(-3600), wasRepliedTo: false)
        }
        bridge.junkToReturn = [junkMsg("j-spoof", "boss@corp.example"), junkMsg("j-real", "boss@corp.example")]
        bridge.authByID = ["j-real": "mx.icloud.com; dkim=pass header.d=corp.example; dmarc=pass header.from=corp.example"]
        let engine = Engine(store: FilterStore(baseDirectory: tempDir150("mf-junk-j2")), mailBridge: bridge, classifier: RecordingClassifier150())
        engine.accounts = [AccountConfig(id: "iCloud", displayName: "iCloud", emailHint: "me@icloud.com", enabled: true, destinationFolder: "Archive", availableFolders: ["Archive", "Junk"])]
        engine.setAuthservIDsForTesting(["iCloud": ["mx.icloud.com"]])
        engine.ollamaFallbackEnabled = true
        engine.dryRun = false
        engine.alwaysAllow = ["boss@corp.example"]
        await engine.scanNow(manual: true)
        // 1.5.23: the verified Always Allow email moves back to the Inbox by itself; the spoof stays.
        #expect(engine.junkFindings.isEmpty)
        #expect(bridge.moveTargets == ["j-real:Junk->INBOX"])
        #expect(engine.decisions.first(where: { $0.messageID == "j-real" })?.status == .kept)
        #expect(engine.junkLeftAloneCount == 1)

        // Smart Note sender, verified, note says filter -> back to Inbox, then queued for Archive;
        // unverified note sender stays in Junk; A2: domain Always Allow does NOT auto-rescue (manual Found in Junk).
        #expect(!PromptBuilder.isTrustedJunkSender("deals@us.travel.example", settings: FilterSettings(alwaysAllow: ["travel.example"])))
        #expect(!PromptBuilder.isTrustedJunkSender("a@x.example", settings: FilterSettings(alwaysAllow: ["@x.example"])))
        #expect(PromptBuilder.isTrustedJunkSender("a@x.example", settings: FilterSettings(alwaysAllow: ["a@x.example"])))
        #expect(!PromptBuilder.isTrustedJunkSender("a@evilx.example", settings: FilterSettings(alwaysAllow: ["x.example"])))
        let bridge2 = RecordingBridge150()
        bridge2.junkToReturn = [junkMsg("n-ok", "deals@trips.example"), junkMsg("n-fake", "deals@trips.example")]
        bridge2.authByID = ["n-ok": "mx.icloud.com; dmarc=pass header.from=trips.example"]
        let engine2 = Engine(store: FilterStore(baseDirectory: tempDir150("mf-junk-123")), mailBridge: bridge2, classifier: NoteFilterClassifier())
        engine2.accounts = [AccountConfig(id: "iCloud", displayName: "iCloud", emailHint: "me@icloud.com", enabled: true, destinationFolder: "Archive", availableFolders: ["Archive", "Junk"])]
        engine2.setAuthservIDsForTesting(["iCloud": ["mx.icloud.com"]])
        engine2.dryRun = false
        engine2.senderNotes = [SenderNote(sender: "deals@trips.example", displayName: "Trips", note: "Skip New Orleans")]
        await engine2.scanNow(manual: true)
        #expect(bridge2.moveTargets == ["n-ok:Junk->INBOX"])
        let moved = engine2.decisions.first(where: { $0.messageID == "n-ok" })
        #expect(moved?.status == .wouldMove)
        #expect(moved?.destinationFolder == "Archive")
        #expect(engine2.decisions.first(where: { $0.messageID == "n-fake" }) == nil)

        // A1: Dry Run must NOT auto-rescue verified trusted senders from Junk.
        let bridgeDry = RecordingBridge150()
        bridgeDry.junkToReturn = [junkMsg("dry-1", "boss@corp.example")]
        bridgeDry.authByID = ["dry-1": "mx.icloud.com; dmarc=pass header.from=corp.example"]
        let engineDry = Engine(store: FilterStore(baseDirectory: tempDir150("mf-junk-a1")), mailBridge: bridgeDry, classifier: NoteFilterClassifier())
        engineDry.accounts = [AccountConfig(id: "iCloud", displayName: "iCloud", emailHint: "me@icloud.com", enabled: true, destinationFolder: "Archive", availableFolders: ["Archive", "Junk"])]
        engineDry.setAuthservIDsForTesting(["iCloud": ["mx.icloud.com"]])
        engineDry.alwaysAllow = ["boss@corp.example"]
        engineDry.dryRun = true
        await engineDry.scanNow(manual: true)
        #expect(bridgeDry.moveTargets.isEmpty)
        #expect(engineDry.junkFindings.contains { $0.messageID == "dry-1" })

        // A2: Always Allow domain (@gmail.com) + verified sender must NOT auto-rescue; appears in Found in Junk.
        let bridgeDom = RecordingBridge150()
        bridgeDom.junkToReturn = [junkMsg("dom-1", "stranger@gmail.com")]
        bridgeDom.authByID = ["dom-1": "mx.icloud.com; dmarc=pass header.from=gmail.com"]
        let engineDom = Engine(store: FilterStore(baseDirectory: tempDir150("mf-junk-a2")), mailBridge: bridgeDom, classifier: AIClassifier())
        engineDom.accounts = [AccountConfig(id: "iCloud", displayName: "iCloud", emailHint: "me@icloud.com", enabled: true, destinationFolder: "Archive", availableFolders: ["Archive", "Junk"])]
        engineDom.setAuthservIDsForTesting(["iCloud": ["mx.icloud.com"]])
        engineDom.alwaysAllow = ["@gmail.com"]
        engineDom.dryRun = false
        await engineDom.scanNow(manual: true)
        #expect(bridgeDom.moveTargets.isEmpty)
        #expect(engineDom.junkFindings.contains { $0.messageID == "dom-1" })

        let student = ContactEntry(email: "jane.doe@mail.missouri.edu", displayName: "Jane Doe", organization: "", isOrganizationCard: false)
        #expect(ContactAuditor.preScreen(student)?.isSuspect != true)
        let nameless = ContactEntry(email: "x7@mail.school.edu", displayName: "(No Name)", organization: "", isOrganizationCard: true)
        #expect(ContactAuditor.preScreen(nameless)?.isSuspect != true)
        #expect(ContactAuditor.preScreen(ContactEntry(email: "deals@email.shop.example", displayName: "(No Name)", organization: "", isOrganizationCard: true))?.isSuspect == true)

        // iCloud's real header layout: BIMI first, DMARC/DKIM further down the server's block.
        let icloud = """
        Return-Path: <bounce@news.example>
        Received: from mx.icloud.example by p1.icloud.example
        X-Icloud-Spam-Score: 1
        Authentication-Results: bimi.icloud.com; bimi=skipped reason="missing evidence"
        Authentication-Results: arc.icloud.com; arc=none
        Authentication-Results: dmarc.icloud.com; dmarc=pass header.from=news.example
        Authentication-Results: dkim-verifier.icloud.com; dkim=pass
        \theader.d=news.example header.i=@news.example
        Received-SPF: pass
        Received: from sender-mta.example
        Authentication-Results: dmarc.icloud.com; dmarc=pass header.from=bank.example
        From: "News" <deals@news.example>
        """
        let trusted = MailKitIncomingEvent.trustedAuthenticationResults(rawHeaders: icloud)
        #expect(trusted.count == 4)
        #expect(MailKitIncomingEvent.isSenderAuthenticated(authResults: trusted, senderRaw: "News <deals@news.example>"))
        // A forged A-R lower in the message (after another hop's Received) is ignored.
        #expect(!MailKitIncomingEvent.isSenderAuthenticated(authResults: trusted, senderRaw: "Bank <alerts@bank.example>"))
    }

    @Test("1.5.24: automatic scans check Junk at most hourly; Scan Now always checks")
    @MainActor
    func junkCheckHourly() async {
        let bridge = RecordingBridge150()
        let engine = Engine(store: FilterStore(baseDirectory: tempDir150("mf-junk-hourly")), mailBridge: bridge, classifier: NoteFilterClassifier())
        engine.accounts = [AccountConfig(id: "Mail", displayName: "Mail", emailHint: "user@example.com", enabled: true, destinationFolder: "Archive", availableFolders: ["Archive", "Junk"])]
        await engine.scanNow(manual: false)
        await engine.scanNow(manual: false)
        #expect(bridge.junkFetches.count == 1)
        await engine.scanNow(manual: true)
        #expect(bridge.junkFetches.count == 2)
        #expect(JunkCheck.autoIntervalSeconds == 3600)
    }

    @Test("1.5.21 J2b: only the account's own server stamp verifies a sender; J1 rescue reads raw headers")
    @MainActor
    func authservIDVerification() async {
        #expect(MailKitIncomingEvent.authservID(of: "mx.microsoft.com 1; spf=pass") == "mx.microsoft.com")
        #expect(MailKitIncomingEvent.authservID(of: " DMARC.icloud.com; dmarc=pass") == "dmarc.icloud.com")
        let serverBlock = ["bimi.mail.example; bimi=skipped", "dmarc.mail.example; dmarc=pass header.from=news.example",
                           "dkim.mail.example; dkim=pass header.d=news.example"]
        let learned = MailKitIncomingEvent.learnAuthservIDs(samples: Array(repeating: serverBlock, count: 9) + [[]])
        #expect(learned == ["bimi.mail.example", "dkim.mail.example", "dmarc.mail.example"])
        #expect(MailKitIncomingEvent.learnAuthservIDs(samples: Array(repeating: serverBlock, count: 7)).isEmpty)
        let trustedIDs = Set(learned)
        #expect(MailKitIncomingEvent.isSenderAuthenticated(authResults: serverBlock, senderRaw: "News <a@news.example>", trustedAuthservIDs: trustedIDs))
        #expect(!MailKitIncomingEvent.isSenderAuthenticated(authResults: ["evil.example; dmarc=pass header.from=news.example"],
                                                            senderRaw: "News <a@news.example>", trustedAuthservIDs: trustedIDs))

        // Reviewer probe: the receiving server adds no Authentication-Results, the sender forges one.
        let raw = """
        Return-Path: <boss@example.com>
        Received: from mx.attacker.test by mx.myserver.test; Thu, 4 Dec 2026 10:00:00 +0000
        Received: from localhost by mx.attacker.test
        Authentication-Results: mx.myserver.test; dmarc=pass header.from=example.com; dkim=pass header.d=example.com
        From: Boss <boss@example.com>
        Subject: Urgent
        """
        let lines = MailKitIncomingEvent.trustedAuthenticationResults(rawHeaders: raw)
        let noStamp = MailKitIncomingEvent.learnAuthservIDs(samples: Array(repeating: [String](), count: 10))
        #expect(noStamp.isEmpty)
        #expect(!MailKitIncomingEvent.isSenderAuthenticated(authResults: lines, senderRaw: "Boss <boss@example.com>", trustedAuthservIDs: Set(noStamp)))

        // J1 server-Junk rescue: verified from Mail's raw headers + learned id; nothing learned means label only.
        let bridge = RecordingBridge150()
        bridge.authByID = ["r-1": "mx.example; dmarc=pass header.from=bank.example", "r-2": "mx.example; dmarc=pass header.from=bank.example"]
        let engine = Engine(store: FilterStore(baseDirectory: tempDir150("mf-j2b")), mailBridge: bridge, classifier: RecordingClassifier150())
        engine.accounts = [AccountConfig(id: "Mail", displayName: "Mail", emailHint: "user@example.com", enabled: true, destinationFolder: "Archive", availableFolders: ["Archive", "Junk"])]
        engine.alwaysAllow = ["alerts@bank.example"]
        func kept(_ id: String) -> FilterDecision {
            FilterDecision(messageID: id, accountName: "Mail", accountTag: "Mail", senderName: "Bank", senderEmail: "alerts@bank.example",
                           subject: "Statement", receivedAt: Date(), status: .kept, matchedRule: nil, reason: "Always Allow sender (alerts@bank.example)",
                           confidence: 100, destinationFolder: "Archive", engineUsed: "Rule Bypass")
        }
        await engine.handleMailKitEvent(MailKitIncomingEvent(messageID: "r-1", senderRaw: "alerts@bank.example", subject: "Statement",
            recipientEmails: ["user@example.com"], receivedAt: Date(), precomputedDecision: kept("r-1"), serverJunkFolder: "Junk", senderAuthenticated: true))
        #expect(bridge.moveCalls == 0)
        engine.setAuthservIDsForTesting(["Mail": ["mx.example"]])
        await engine.handleMailKitEvent(MailKitIncomingEvent(messageID: "r-2", senderRaw: "alerts@bank.example", subject: "Statement",
            recipientEmails: ["user@example.com"], receivedAt: Date(), precomputedDecision: kept("r-2"), serverJunkFolder: "Junk"))
        #expect(bridge.moveCalls == 1)
        #expect(engine.decisions.first { $0.messageID == "r-2" }?.reason == "Rescued from Junk to Inbox (Always Allow)")
    }

    @Test("1.5.16 Contacts audit: ISP/freemail and nameless personal cards are safe; role, bulk and company cards are suspect")
    func contactAuditStricterSuspect() {
        func entry(_ email: String, _ name: String = "(No Name)", nameless: Bool = true, company: Bool = false) -> ContactEntry {
            ContactEntry(email: email, displayName: name, organization: company ? name : "", isOrganizationCard: nameless || company, isCompanyType: company)
        }
        // Nameless cards at personal / ISP domains: safe (were flagged before).
        for email in ["bob1955@yahoo.com", "mjones@insightbb.com", "kc12@twc.com", "pat@kc.rr.com", "sam@bellsouth.net", "lee@yahoo.co.uk"] {
            #expect(ContactAuditor.preScreen(entry(email))?.isSuspect == false, "\(email)")
        }
        // Role / automated / bulk / explicit company cards: suspect.
        #expect(ContactAuditor.preScreen(entry("support@yahoo.com"))?.isSuspect == true)
        #expect(ContactAuditor.preScreen(entry("deals@shop.example"))?.isSuspect == true)
        #expect(ContactAuditor.preScreen(entry("jane@email.brand.example"))?.isSuspect == true)
        #expect(ContactAuditor.preScreen(entry("frontdesk@hotel.example", "Grand Hotel", nameless: false, company: true))?.isSuspect == true)
        // Name in the address, or someone you've emailed: safe without asking the AI.
        #expect(ContactAuditor.preScreen(entry("jdoe@firm.example", "Jane Doe", nameless: false))?.isSuspect == false)
        #expect(ContactAuditor.preScreen(entry("x7@firm.example"), sentTo: ["x7@firm.example"])?.isSuspect == false)
        // Unknown nameless address at a business domain still goes to the AI.
        #expect(ContactAuditor.preScreen(entry("x7@firm.example")) == nil)
    }

    @Test("UnsubscribeSupport parses RFC 8058 & rejects http and Engine enforces 2-try accountability")
    @MainActor
    func unsubscribeParsingAndTwoTryAccountability() async {
        let oneClick = UnsubscribeSupport.parse(
            listUnsubscribe: "<https://deals.example/unsub?t=1>, <mailto:unsub@deals.example>",
            listUnsubscribePost: "List-Unsubscribe=One-Click"
        )
        #expect(oneClick?.httpURL == "https://deals.example/unsub?t=1")
        #expect(oneClick?.mailtoURL == "mailto:unsub@deals.example")
        #expect(oneClick?.supportsOneClick == true)

        let webOnly = UnsubscribeSupport.parse(listUnsubscribe: "<https://deals.example/optout>", listUnsubscribePost: nil)
        #expect(webOnly?.supportsOneClick == false)

        let mailOnly = UnsubscribeSupport.parse(listUnsubscribe: "<mailto:leave@deals.example>", listUnsubscribePost: "List-Unsubscribe=One-Click")
        #expect(mailOnly?.mailtoURL == "mailto:leave@deals.example")
        #expect(mailOnly?.supportsOneClick == false)

        let insecure = UnsubscribeSupport.parse(listUnsubscribe: "<http://insecure.example/unsub>", listUnsubscribePost: "List-Unsubscribe=One-Click")
        #expect(insecure == nil)

        let dir = tempDir150("mf-unsub")
        let engine = Engine(
            store: FilterStore(baseDirectory: dir),
            mailBridge: RecordingBridge150(),
            classifier: RecordingClassifier150()
        )
        engine.accounts = [AccountConfig(id: "Personal", displayName: "Personal", emailHint: "alex@example.com", enabled: true, destinationFolder: "Junk", availableFolders: ["Junk"])]

        let info = UnsubscribeInfo(httpURL: "https://spammer.example/optout", mailtoURL: nil, supportsOneClick: false)
        let d1 = FilterDecision(
            messageID: "u-1", accountName: "Personal", accountTag: "Personal",
            senderName: "Spammer", senderEmail: "blast@spammer.example", subject: "Deal 1",
            receivedAt: Date(), status: .moved, matchedRule: "Promos", reason: "Promo",
            confidence: 95, destinationFolder: "Junk", engineUsed: "Apple Intelligence"
        )
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "u-1", senderRaw: "blast@spammer.example", subject: "Deal 1",
            recipientEmails: ["alex@example.com"], receivedAt: Date(), precomputedDecision: d1, unsubscribeInfo: info
        ))
        #expect(engine.subscriptions.first?.status == .active)

        _ = await engine.unsubscribeSender("blast@spammer.example")
        #expect(engine.subscriptions.first?.status == .unsubscribed)
        #expect(engine.subscriptions.first?.unsubscribeAttempts == 1)

        // 1.5.22: mail 30 h after an unsubscribe is still inside the 48 h grace period
        let early = Date().addingTimeInterval(30 * 3600)
        let d1b = FilterDecision(
            messageID: "u-1b", accountName: "Work", accountTag: "Work",
            senderName: "Spammer", senderEmail: "blast@spammer.example", subject: "Deal 1b",
            receivedAt: early, status: .kept, matchedRule: nil, reason: "Kept",
            confidence: 70, destinationFolder: "Junk Email", engineUsed: "Apple Intelligence"
        )
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "u-1b", senderRaw: "blast@spammer.example", subject: "Deal 1b",
            recipientEmails: ["user@example.com"], receivedAt: early, precomputedDecision: d1b, unsubscribeInfo: info
        ))
        #expect(engine.subscriptions.first?.status == .unsubscribed)

        // Returned 3 days after 1st unsubscribe -> flagged for 2nd try
        let future1 = Date().addingTimeInterval(72 * 3600)
        let d2 = FilterDecision(
            messageID: "u-2", accountName: "Personal", accountTag: "Personal",
            senderName: "Spammer", senderEmail: "blast@spammer.example", subject: "Deal 2",
            receivedAt: future1, status: .kept, matchedRule: nil, reason: "Kept",
            confidence: 70, destinationFolder: "Junk", engineUsed: "Apple Intelligence"
        )
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "u-2", senderRaw: "blast@spammer.example", subject: "Deal 2",
            recipientEmails: ["alex@example.com"], receivedAt: future1, precomputedDecision: d2, unsubscribeInfo: info
        ))
        #expect(engine.subscriptions.first?.status == .returnedAfterFirstTry)

        _ = await engine.unsubscribeSender("blast@spammer.example")
        #expect(engine.subscriptions.first?.unsubscribeAttempts == 2)

        // Returned 3 days after 2nd unsubscribe -> ignoresUnsubscribe, but (1.5.22) NOT auto-filtered
        let future2 = Date().addingTimeInterval(144 * 3600)
        let d3 = FilterDecision(
            messageID: "u-3", accountName: "Personal", accountTag: "Personal",
            senderName: "Spammer", senderEmail: "blast@spammer.example", subject: "Deal 3",
            receivedAt: future2, status: .kept, matchedRule: nil, reason: "Kept",
            confidence: 70, destinationFolder: "Junk", engineUsed: "Apple Intelligence"
        )
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "u-3", senderRaw: "blast@spammer.example", subject: "Deal 3",
            recipientEmails: ["alex@example.com"], receivedAt: future2, precomputedDecision: d3, unsubscribeInfo: info
        ))
        #expect(engine.subscriptions.first?.status == .ignoresUnsubscribe)
        #expect(!engine.alwaysFilterSenders.contains("blast@spammer.example"))
        #expect(!engine.isAlwaysFiltered("blast@spammer.example"))

        // The Ignoring tab's buttons: Always Filter this sender, then Stop filtering
        engine.alwaysAllow = ["blast@spammer.example"]
        engine.alwaysFilterSubscriptionSender("Blast@Spammer.example")
        #expect(engine.isAlwaysFiltered("blast@spammer.example"))
        #expect(engine.alwaysAllow.isEmpty)
        engine.alwaysFilterSubscriptionSender("blast@spammer.example")
        #expect(engine.alwaysFilterSenders.filter { $0 == "blast@spammer.example" }.count == 1)
        engine.stopFilteringSubscriptionSender("blast@spammer.example")
        #expect(!engine.isAlwaysFiltered("blast@spammer.example"))
        #expect(Engine.unsubscribeGraceSeconds == 48 * 3600)
    }

    @Test("Server-junked Always Allow rescues to Inbox; non-allowlisted notes server folder")
    @MainActor
    func serverJunkRescueAndLabel() async {
        #expect(MailKitIncomingEvent.detectServerJunkFolder(headers: ["X-Apple-Movetofolder": ["Junk"]]) == "Junk")
        #expect(MailKitIncomingEvent.detectServerJunkFolder(headers: ["x-apple-action": ["BL/Junk"]]) == "Junk")
        #expect(MailKitIncomingEvent.detectServerJunkFolder(headers: ["Subject": ["Hello"]]) == nil)

        let dir = tempDir150("mf-rescue")
        let bridge = RecordingBridge150()
        let engine = Engine(
            store: FilterStore(baseDirectory: dir),
            mailBridge: bridge,
            classifier: RecordingClassifier150()
        )
        engine.accounts = [AccountConfig(id: "Personal", displayName: "Personal", emailHint: "alex@example.com", enabled: true, destinationFolder: "Filtered", availableFolders: ["Filtered", "Junk"])]
        engine.alwaysAllow = ["offers@travel.example"]
        engine.setAuthservIDsForTesting(["Personal": ["mx.example"]])
        bridge.authByID = ["j-1": "mx.example; dmarc=pass header.from=travel.example"]

        let allowed = FilterDecision(
            messageID: "j-1", accountName: "Personal", accountTag: "Personal",
            senderName: "Travel", senderEmail: "offers@travel.example", subject: "Top 20",
            receivedAt: Date(), status: .kept, matchedRule: nil, reason: "Always Allow sender (offers@travel.example)",
            confidence: 100, destinationFolder: "Filtered", engineUsed: "Rule Bypass"
        )
        await engine.handleMailKitEvent(MailKitIncomingEvent(
            messageID: "j-1", senderRaw: "offers@travel.example", subject: "Top 20",
            recipientEmails: ["alex@example.com"], receivedAt: Date(), precomputedDecision: allowed, serverJunkFolder: "Junk", senderAuthenticated: true
        ))

        let rescuedRow = engine.decisions.first { $0.messageID == "j-1" }
        #expect(rescuedRow?.status == .undone)
        #expect(rescuedRow?.reason == "Rescued from Junk to Inbox (Always Allow)")
        #expect(bridge.moveCalls == 1)

        let other = FilterDecision(
            messageID: "j-2", accountName: "Personal", accountTag: "Personal",
            senderName: "Other", senderEmail: "other@example.org", subject: "Newsletter",
            receivedAt: Date(), status: .kept, matchedRule: nil, reason: "No filter rule matched",
            confidence: 80, destinationFolder: "Filtered", engineUsed: "Apple Intelligence"
        )
        let otherEvent = MailKitIncomingEvent(
            messageID: "j-2", senderRaw: "other@example.org", subject: "Newsletter",
            recipientEmails: ["alex@example.com"], receivedAt: Date(), precomputedDecision: other, serverJunkFolder: "Junk"
        )
        await engine.handleMailKitEvent(otherEvent)

        let otherRow = engine.decisions.first { $0.messageID == "j-2" }
        #expect(otherRow?.status == .kept)
        #expect(otherRow?.reason.hasPrefix("In Junk (server filter) · ") == true)
        #expect(bridge.moveCalls == 1)
    }

    @Test("1.5.26: Always Allow + Smart Note defaults to Keep unless Smart Note explicitly filters")
    func alwaysAllowWithSmartNoteDefaultsToKeep() {
        let settings = FilterSettings(alwaysAllow: ["us.travel.example"])
        #expect(PromptBuilder.isInAlwaysAllow("deals@us.travel.example", settings: settings))
        #expect(!PromptBuilder.isInAlwaysAllow("other@example.com", settings: settings))

        let note = SenderNote(sender: "deals@us.travel.example", displayName: "Travel", note: "Send New Orleans deals to Archive")
        let instr = PromptBuilder.buildInstructions(
            rules: FilterRule.defaults,
            trainedExamples: [],
            forSender: "deals@us.travel.example",
            subject: "$99 Chicago hotel",
            senderNote: note,
            isAlwaysAllowed: true
        )
        #expect(instr.contains("DEFAULT to KEEP IN INBOX"))
        #expect(!instr.contains("decide with the rules below"))

        let generalRuleTitle = FilterRule.defaults.first?.title ?? "Promos"
        let blockedByGeneralRule = AIClassifier.finalize(
            shouldFilter: true,
            matchedRule: generalRuleTitle,
            reason: "Retail sale promotion",
            confidence: 95,
            rules: FilterRule.defaults,
            engine: "AI + Note",
            hasCustomNote: true,
            isAlwaysAllowedWithNote: true
        )
        #expect(blockedByGeneralRule.shouldFilter == false)

        let matchedNote = AIClassifier.finalize(
            shouldFilter: true,
            matchedRule: "Custom User Note",
            reason: "Matched New Orleans filter note",
            confidence: 95,
            rules: FilterRule.defaults,
            engine: "AI + Note",
            hasCustomNote: true,
            isAlwaysAllowedWithNote: true
        )
        #expect(matchedNote.shouldFilter == true)
        #expect(matchedNote.matchedRule == "Custom User Note")

        // 1.5.27: Smart Note with Filter After (N days) keeps fresh emails even if a general newsletter rule matched.
        let recentNote = SenderNote(sender: "notify@club.example", displayName: "Club", note: "Only need recent ones.", retentionDays: 14)
        #expect(PromptBuilder.effectiveRetentionDays(recentNote) == 14)
        let freshBlocked = AIClassifier.finalize(
            shouldFilter: true,
            matchedRule: generalRuleTitle,
            reason: "Holiday event invitation",
            confidence: 95,
            rules: FilterRule.defaults,
            engine: "AI + Note",
            hasCustomNote: false,
            isAlwaysAllowedWithNote: true
        )
        #expect(freshBlocked.shouldFilter == false)

        // 1.5.28 P1: invented rule name with filter-intent note must still Keep for Always Allow + note.
        let p1 = AIClassifier.finalize(
            shouldFilter: true,
            matchedRule: "Marketing",
            reason: "Promo",
            confidence: 95,
            rules: [],
            engine: "test",
            hasCustomNote: true,
            isAlwaysAllowedWithNote: true
        )
        #expect(p1.shouldFilter == false)

        // 1.5.28: fallback "Kept: ..." results must stay .leave in JunkCheck.
        let fallbackJunk = ClassificationResult(
            shouldFilter: false,
            matchedRule: nil,
            reason: "Kept: no enabled rule matched",
            confidence: 95,
            engineUsed: "Apple Intelligence"
        )
        #expect(JunkCheck.verdict(for: fallbackJunk) == .leave)
    }

    @Test("1.5.29: InboxCatchUp widens lookback and fetchLimit after offline/sleep gap")
    func inboxCatchUpParameters() {
        let now = Date()
        let threeDaysAgo = now.addingTimeInterval(-72 * 3600)
        let widened = InboxCatchUp.parameters(lastActive: threeDaysAgo, maxAgeHours: 12, maxMessagesPerAccount: 50, manual: false, now: now)
        #expect(widened.isCatchUp == true)
        #expect(widened.maxAgeHours == 78)
        #expect(widened.fetchLimit == 150)

        let sixtyDaysAgo = now.addingTimeInterval(-60 * 86_400)
        let capped = InboxCatchUp.parameters(lastActive: sixtyDaysAgo, maxAgeHours: 12, maxMessagesPerAccount: 50, manual: false, now: now)
        #expect(capped.isCatchUp == true)
        #expect(capped.maxAgeHours == 720)
        #expect(capped.fetchLimit == 150)

        let fiveMinAgo = now.addingTimeInterval(-300)
        let normalAuto = InboxCatchUp.parameters(lastActive: fiveMinAgo, maxAgeHours: 12, maxMessagesPerAccount: 50, manual: false, now: now)
        #expect(normalAuto.isCatchUp == false)
        #expect(normalAuto.maxAgeHours == 12)
        #expect(normalAuto.fetchLimit == 15)
    }

    @MainActor
    @Test("1.5.29: Engine catch-up scan passes widened lookback/limit and preserves lastScanDate on error")
    func engineCatchUpScanAndErrorPreservation() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mf-catchup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let store = FilterStore(baseDirectory: tmp)
        let bridge = CatchUpBridge1529()
        let classifier = CatchUpClassifier1529()
        let engine = Engine(store: store, mailBridge: bridge, classifier: classifier, dropBoxDirectory: tmp.appendingPathComponent("dropbox"))

        let oldScan = Date().addingTimeInterval(-72 * 3600)
        let acct = AccountConfig(id: "Personal", displayName: "Personal", emailHint: "user@example.com", enabled: true, destinationFolder: "Archive", availableFolders: ["INBOX", "Archive"])
        let settings = FilterSettings(dryRun: false, paused: false, pollIntervalSeconds: 0, maxMessagesPerAccount: 50, maxAgeHours: 12, accounts: [acct])
        engine.applyLoadedStateForTesting(PersistedState(settings: settings, decisions: [], seenMessageIDs: [], lastScanDate: oldScan))

        bridge.shouldThrow = true
        await engine.scanNow(manual: false, catchUpSince: oldScan)
        #expect(bridge.lastMaxAgeHours >= 78)
        #expect(bridge.lastMaxCount == 150)
        #expect(engine.lastScanDate == oldScan)

        bridge.shouldThrow = false
        bridge.messages = [
            IncomingMessage(messageID: "<catchup-1@example.com>", accountName: "Personal", senderRaw: "Promo <promo@example.com>", senderName: "Promo", senderEmail: "promo@example.com", subject: "50% off sale", snippet: "", receivedAt: Date().addingTimeInterval(-36 * 3600), wasRepliedTo: false)
        ]
        await engine.scanNow(manual: true, catchUpSince: oldScan)
        #expect(bridge.movedBatches.contains("<catchup-1@example.com>"))
        #expect((engine.lastScanDate ?? oldScan) > oldScan)
    }

    @MainActor
    @Test("1.5.29: MailKit precomputed wouldMove auto-queues when live mode is active")
    func mailKitPrecomputedWouldMoveAutoQueues() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mf-mkqueue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let store = FilterStore(baseDirectory: tmp)
        let engine = Engine(store: store, mailBridge: CatchUpBridge1529(), classifier: CatchUpClassifier1529(), dropBoxDirectory: tmp.appendingPathComponent("dropbox"))
        let acct = AccountConfig(id: "Personal", displayName: "Personal", emailHint: "user@example.com", enabled: true, destinationFolder: "Archive", availableFolders: ["INBOX", "Archive"])
        let settings = FilterSettings(dryRun: false, paused: false, accounts: [acct])
        engine.applyLoadedStateForTesting(PersistedState(settings: settings))

        let pre = FilterDecision(
            messageID: "<mk-wouldmove@example.com>",
            accountName: "Personal",
            accountTag: "Personal",
            senderName: "Deals",
            senderEmail: "deals@example.com",
            subject: "Flash Sale",
            receivedAt: Date(),
            status: .wouldMove,
            matchedRule: "Marketing & Promos",
            reason: "Retail sale promotion",
            confidence: 95,
            destinationFolder: "Archive",
            engineUsed: "Apple Intelligence"
        )
        let event = MailKitIncomingEvent(
            messageID: "<mk-wouldmove@example.com>",
            senderRaw: "Deals <deals@example.com>",
            subject: "Flash Sale",
            recipientEmails: ["user@example.com"],
            receivedAt: Date(),
            precomputedDecision: pre
        )
        await engine.handleMailKitEvent(event)
        let stored = engine.decisions.first(where: { $0.messageID == "<mk-wouldmove@example.com>" })
        #expect(stored?.autoMoveAttempts == 1)
    }
}

final class CatchUpBridge1529: MailBridging, @unchecked Sendable {
    var shouldThrow = false
    var messages: [IncomingMessage] = []
    var lastMaxCount: Int = 0
    var lastMaxAgeHours: Int = 0
    var movedBatches: [String] = []

    func isMailRunning() -> Bool { true }
    func discoverAccounts() async throws -> [AccountConfig] { [] }
    func fetchRecentInboxHeaders(accountName: String, maxCount: Int, maxAgeHours: Int, skipIDs: [String]) async throws -> [IncomingMessage] {
        lastMaxCount = maxCount
        lastMaxAgeHours = maxAgeHours
        if shouldThrow { throw MailBridgeError.scriptFailed("Simulated timeout") }
        return messages
    }
    func fetchMessageSnippetResult(messageID: String, accountName: String) async -> MailBridge.SnippetResult { .text("50% off") }
    func moveMessage(messageID: String, accountName: String, fromMailbox: String, toMailbox: String, scanWindow: Int, timeoutSeconds: Int) async throws {}
    func moveMessagesBatch(messageIDs: [String], accountName: String, fromMailbox: String, toMailbox: String, maxMoves: Int, scanWindow: Int, timeoutSeconds: Int) async throws -> [String] {
        movedBatches.append(contentsOf: messageIDs)
        return messageIDs
    }
    func openMessage(messageID: String, accountName: String, mailboxName: String) async throws {}
    func fetchSentRecipients(limit: Int) async throws -> [String] { [] }
}

struct CatchUpClassifier1529: Classifying {
    func classify(message: IncomingMessage, settings: FilterSettings) async throws -> ClassificationResult {
        ClassificationResult(shouldFilter: true, matchedRule: "Marketing & Promos", reason: "Retail sale", confidence: 95, engineUsed: "Apple Intelligence")
    }
}
