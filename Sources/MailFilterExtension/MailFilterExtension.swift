import Foundation
import MailKit

@objc(MailFilterExtension)
final class MailFilterExtension: NSObject, MEExtension {
    func handlerForMessageActions() -> any MEMessageActionHandler {
        MailFilterActionHandler()
    }
}

final class MailFilterActionHandler: NSObject, MEMessageActionHandler {
    private static let bodyRequestLock = NSLock()
    private static var askedForBody: Set<String> = []

    var requiredHeaders: [String] {
        ["message-id", "list-unsubscribe", "list-unsubscribe-post", "x-apple-movetofolder", "x-apple-action", "authentication-results"]
    }

    func decideAction(
        for message: MEMessage,
        completionHandler: @escaping (MEMessageActionDecision?) -> Void
    ) {
        guard message.state == .received else {
            completionHandler(nil)
            return
        }

        let rawID = message.headers?["message-id"]?.first
            ?? message.headers?["Message-ID"]?.first
            ?? ""
        let normalizedID = MailKitIncomingEvent.normalizeMessageID(rawID)
        let senderRaw = message.fromAddress.rawString
        let subject = message.subject
        let recipientEmails = message.allRecipientAddresses.compactMap { $0.addressString ?? $0.rawString }
        let receivedAt = message.__dateReceived ?? Date()

        guard let config = MailKitDropBox.readConfig() else {
            // Legacy fallback before main app has synced config.json.
            if Date().timeIntervalSince(receivedAt) <= 86400 * 3 {
                let event = MailKitIncomingEvent(
                    messageID: normalizedID,
                    senderRaw: senderRaw,
                    subject: subject,
                    recipientEmails: recipientEmails,
                    receivedAt: receivedAt
                )
                postToMainApp(for: message, event)
            }
            completionHandler(nil)
            return
        }

        guard !config.settings.paused else {
            completionHandler(nil)
            return
        }

        let maxAgeSeconds = Double(max(1, config.settings.maxAgeHours)) * 3600
        guard Date().timeIntervalSince(receivedAt) <= maxAgeSeconds else {
            completionHandler(nil)
            return
        }

        let appAlive = MailKitDropBox.isAppAlive()
        var settings = config.resolvedSettings()
        if !appAlive {
            // Classify + report only when main app is quit/inactive; never move autonomously.
            settings.dryRun = true
        }
        // Sandboxed .appex has no network entitlement for localhost Ollama; fall back to main app if needed.
        settings.ollamaFallbackEnabled = false

        guard let account = AccountMatcher.matchAccount(for: recipientEmails, in: settings.accounts) else {
            completionHandler(nil)
            return
        }

        let parsedSender = SenderParser.parse(senderRaw)
        var msg = IncomingMessage(
            messageID: normalizedID,
            accountName: account.id,
            senderRaw: senderRaw,
            senderName: parsedSender.name,
            senderEmail: parsedSender.email,
            subject: subject.isEmpty ? "(No Subject)" : subject,
            snippet: "",
            receivedAt: receivedAt,
            wasRepliedTo: false
        )

        let usedNuanced = PromptBuilder.isNuancedSender(msg.senderEmail, settings: settings)
        let nativeMove: MEMessageAction? = {
            switch AccountMatcher.nativeMoveKind(account.destinationFolder) {
            case "archive": return .moveToArchive
            case "junk": return .moveToJunk
            default: return nil
            }
        }()

        // 1. 0ms Deterministic Bypass (no body needed).
        if let bypassReason = PromptBuilder.shouldBypass(message: msg, settings: settings) {
            let decision = FilterDecision(
                messageID: msg.messageID,
                accountName: account.id,
                accountTag: account.shortTag,
                senderName: msg.senderName,
                senderEmail: msg.senderEmail,
                subject: msg.subject,
                receivedAt: msg.receivedAt,
                status: .kept,
                matchedRule: nil,
                reason: bypassReason,
                confidence: 100,
                destinationFolder: account.destinationFolder,
                engineUsed: "Rule Bypass",
                latencyMs: 0,
                decisionNote: "Bypassed AI deterministically: \(bypassReason)",
                usedNuancedContext: usedNuanced
            )
            postToMainApp(for: message, MailKitIncomingEvent(
                messageID: msg.messageID,
                senderRaw: senderRaw,
                subject: subject,
                recipientEmails: recipientEmails,
                receivedAt: receivedAt,
                precomputedDecision: decision
            ))
            completionHandler(nil)
            return
        }

        // 2. 0ms Deterministic Auto-Filter (no body needed).
        if let autoFilterReason = PromptBuilder.shouldAutoFilter(message: msg, settings: settings) {
            if !settings.dryRun, let nativeMove {
                let decision = FilterDecision(
                    messageID: msg.messageID,
                    accountName: account.id,
                    accountTag: account.shortTag,
                    senderName: msg.senderName,
                    senderEmail: msg.senderEmail,
                    subject: msg.subject,
                    receivedAt: msg.receivedAt,
                    status: .moved,
                    matchedRule: "Trained Filter",
                    reason: autoFilterReason,
                    confidence: 100,
                    destinationFolder: account.destinationFolder,
                    engineUsed: "Trained Rule (Native)",
                    latencyMs: 0,
                    decisionNote: "Moved natively via MailKit (\(autoFilterReason))",
                    usedNuancedContext: usedNuanced
                )
                postToMainApp(for: message, MailKitIncomingEvent(
                    messageID: msg.messageID,
                    senderRaw: senderRaw,
                    subject: subject,
                    recipientEmails: recipientEmails,
                    receivedAt: receivedAt,
                    precomputedDecision: decision
                ))
                completionHandler(.action(nativeMove))
                return
            } else if settings.dryRun {
                let decision = FilterDecision(
                    messageID: msg.messageID,
                    accountName: account.id,
                    accountTag: account.shortTag,
                    senderName: msg.senderName,
                    senderEmail: msg.senderEmail,
                    subject: msg.subject,
                    receivedAt: msg.receivedAt,
                    status: .wouldMove,
                    matchedRule: "Trained Filter",
                    reason: autoFilterReason,
                    confidence: 100,
                    destinationFolder: account.destinationFolder,
                    engineUsed: "Trained Rule",
                    latencyMs: 0,
                    decisionNote: "Matched trained repeat-filter rule (\(autoFilterReason))",
                    usedNuancedContext: usedNuanced
                )
                postToMainApp(for: message, MailKitIncomingEvent(
                    messageID: msg.messageID,
                    senderRaw: senderRaw,
                    subject: subject,
                    recipientEmails: recipientEmails,
                    receivedAt: receivedAt,
                    precomputedDecision: decision
                ))
                completionHandler(nil)
                return
            } else {
                // Custom non-Junk destination folder in live mode: hand off to main app.
                postToMainApp(for: message, MailKitIncomingEvent(
                    messageID: msg.messageID,
                    senderRaw: senderRaw,
                    subject: subject,
                    recipientEmails: recipientEmails,
                    receivedAt: receivedAt
                ))
                completionHandler(nil)
                return
            }
        }

        // 3. Body check via native invokeAgainWithBody (ask at most once per message; 0 AppleScript).
        let needsBody = settings.includeMessageBody || usedNuanced
        if needsBody && message.rawData == nil {
            if Self.recordBodyRequestIfFirst(normalizedID) {
                completionHandler(.invokeAgainWithBody)
                return
            }
            postToMainApp(for: message, MailKitIncomingEvent(
                messageID: msg.messageID,
                senderRaw: senderRaw,
                subject: subject,
                recipientEmails: recipientEmails,
                receivedAt: receivedAt
            ))
            completionHandler(nil)
            return
        }
        if let rawData = message.rawData {
            msg.snippet = RFC822Snippet.extract(from: rawData)
        }

        // 4. On-device AI classification inside the extension.
        Task {
            do {
                let result = try await AIClassifier().classify(message: msg, settings: settings)
                if result.shouldFilter && !settings.dryRun, let nativeMove {
                    let decision = FilterDecision(
                        messageID: msg.messageID,
                        accountName: account.id,
                        accountTag: account.shortTag,
                        senderName: msg.senderName,
                        senderEmail: msg.senderEmail,
                        subject: msg.subject,
                        receivedAt: msg.receivedAt,
                        status: .moved,
                        matchedRule: result.matchedRule,
                        reason: result.reason,
                        confidence: result.confidence,
                        destinationFolder: account.destinationFolder,
                        engineUsed: "\(result.engineUsed) (Native)",
                        latencyMs: result.latencyMs,
                        decisionNote: result.traceNote.isEmpty ? nil : result.traceNote,
                        usedNuancedContext: usedNuanced
                    )
                    self.postToMainApp(for: message, MailKitIncomingEvent(
                        messageID: msg.messageID,
                        senderRaw: senderRaw,
                        subject: subject,
                        recipientEmails: recipientEmails,
                        receivedAt: receivedAt,
                        precomputedDecision: decision
                    ))
                    completionHandler(.action(nativeMove))
                } else if !result.shouldFilter {
                    let decision = FilterDecision(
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
                        destinationFolder: account.destinationFolder,
                        engineUsed: result.engineUsed,
                        latencyMs: result.latencyMs,
                        decisionNote: result.traceNote.isEmpty ? nil : result.traceNote,
                        usedNuancedContext: usedNuanced
                    )
                    self.postToMainApp(for: message, MailKitIncomingEvent(
                        messageID: msg.messageID,
                        senderRaw: senderRaw,
                        subject: subject,
                        recipientEmails: recipientEmails,
                        receivedAt: receivedAt,
                        precomputedDecision: decision
                    ))
                    completionHandler(nil)
                } else if settings.dryRun {
                    let decision = FilterDecision(
                        messageID: msg.messageID,
                        accountName: account.id,
                        accountTag: account.shortTag,
                        senderName: msg.senderName,
                        senderEmail: msg.senderEmail,
                        subject: msg.subject,
                        receivedAt: msg.receivedAt,
                        status: .wouldMove,
                        matchedRule: result.matchedRule,
                        reason: result.reason,
                        confidence: result.confidence,
                        destinationFolder: account.destinationFolder,
                        engineUsed: result.engineUsed,
                        latencyMs: result.latencyMs,
                        decisionNote: result.traceNote.isEmpty ? nil : result.traceNote,
                        usedNuancedContext: usedNuanced
                    )
                    self.postToMainApp(for: message, MailKitIncomingEvent(
                        messageID: msg.messageID,
                        senderRaw: senderRaw,
                        subject: subject,
                        recipientEmails: recipientEmails,
                        receivedAt: receivedAt,
                        precomputedDecision: decision
                    ))
                    completionHandler(nil)
                } else {
                    // Custom non-Junk destination folder: hand off with snippet already extracted.
                    self.postToMainApp(for: message, MailKitIncomingEvent(
                        messageID: msg.messageID,
                        senderRaw: senderRaw,
                        subject: subject,
                        recipientEmails: recipientEmails,
                        receivedAt: receivedAt,
                        snippet: msg.snippet
                    ))
                    completionHandler(nil)
                }
            } catch {
                // Fall back to main app (e.g., if Ollama fallback is enabled or on-device AI is busy).
                self.postToMainApp(for: message, MailKitIncomingEvent(
                    messageID: msg.messageID,
                    senderRaw: senderRaw,
                    subject: subject,
                    recipientEmails: recipientEmails,
                    receivedAt: receivedAt,
                    snippet: msg.snippet
                ))
                completionHandler(nil)
            }
        }
    }

    private static func recordBodyRequestIfFirst(_ messageID: String) -> Bool {
        guard !messageID.isEmpty else { return false }
        bodyRequestLock.lock()
        defer { bodyRequestLock.unlock() }
        if askedForBody.count > 500 {
            askedForBody.removeAll(keepingCapacity: true)
        }
        return askedForBody.insert(messageID).inserted
    }

    private func postToMainApp(for message: MEMessage, _ event: MailKitIncomingEvent) {
        var enriched = event
        if enriched.unsubscribeInfo == nil {
            let unsub = message.headers?["list-unsubscribe"]?.first ?? message.headers?["List-Unsubscribe"]?.first
            let post = message.headers?["list-unsubscribe-post"]?.first ?? message.headers?["List-Unsubscribe-Post"]?.first
            enriched.unsubscribeInfo = UnsubscribeSupport.parse(listUnsubscribe: unsub, listUnsubscribePost: post)
        }
        if enriched.serverJunkFolder == nil {
            enriched.serverJunkFolder = MailKitIncomingEvent.detectServerJunkFolder(headers: message.headers)
        }
        if enriched.senderAuthenticated == nil {
            enriched.senderAuthenticated = MailKitIncomingEvent.isSenderAuthenticated(headers: message.headers, senderRaw: enriched.senderRaw)
        }
        guard MailKitDropBox.writeEvent(enriched) else { return }
        DistributedNotificationCenter.default().postNotificationName(
            MailKitIncomingEvent.notificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
