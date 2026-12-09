import Foundation
import FoundationModels

public protocol Classifying: Sendable {
    func classify(message: IncomingMessage, settings: FilterSettings) async throws -> ClassificationResult
    func prewarm(settings: FilterSettings)
}

public extension Classifying {
    /// Default: nothing to prewarm.
    func prewarm(settings: FilterSettings) {}
}

public struct ClassificationResult: Equatable, Sendable {
    public var shouldFilter: Bool
    public var matchedRule: String?
    public var reason: String
    public var confidence: Int
    public var engineUsed: String
    public var latencyMs: Int
    public var traceNote: String

    public init(
        shouldFilter: Bool,
        matchedRule: String?,
        reason: String,
        confidence: Int,
        engineUsed: String,
        latencyMs: Int = 0,
        traceNote: String = ""
    ) {
        self.shouldFilter = shouldFilter
        self.matchedRule = matchedRule
        self.reason = reason
        self.confidence = confidence
        self.engineUsed = engineUsed
        self.latencyMs = latencyMs
        self.traceNote = traceNote
    }
}

@available(macOS 26.0, *)
@Generable
struct ModelVerdict {
    @Guide(description: "One short plain-English phrase under 55 characters saying what kind of email this is")
    var reason: String

    @Guide(description: "Exact title of the ONE enabled filter rule this email clearly matches, or the word none")
    var matchedRule: String

    @Guide(description: "true only if matchedRule is not none and this email clearly fits that rule; false to keep in Inbox")
    var shouldFilter: Bool

    @Guide(description: "How certain the decision is", .range(50...100))
    var confidence: Int
}

public enum AIClassifierError: Error, LocalizedError {
    case appleIntelligenceUnavailable(String)
    case ollamaFailed(String)
    case retryLater(String)

    public var errorDescription: String? {
        switch self {
        case .appleIntelligenceUnavailable(let msg): return msg
        case .ollamaFailed(let msg): return msg
        case .retryLater(let msg): return msg
        }
    }
}

public struct AIClassifier: Classifying, Sendable {
    public static let minFilterConfidence = 80
    private static let localModelCache = LocalModelCache()

    actor LocalModelCache {
        private var verdicts: [String: Bool] = [:]
        func get(_ name: String) -> Bool? { verdicts[name] }
        func set(_ name: String, _ ok: Bool) { verdicts[name] = ok }
    }

    public init() {}

    /// Claude #16: load the on-device model before the first classification of a scan, so the first
    /// message does not pay the model-load cost. Called only when at least one message will reach the AI.
    public func prewarm(settings: FilterSettings) {
        guard SystemLanguageModel.default.isAvailable else { return }
        let session = LanguageModelSession(
            model: SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations),
            instructions: PromptBuilder.buildInstructions(rules: settings.rules, trainedExamples: settings.trainedExamples, forSender: "")
        )
        session.prewarm()
    }

    public static func availabilitySummary() -> (available: Bool, label: String) {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            return (true, "On-Device AI")
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return (false, "Mac not eligible")
            case .appleIntelligenceNotEnabled:
                return (false, "Enable Apple Intelligence")
            case .modelNotReady:
                return (false, "Model downloading…")
            @unknown default:
                return (false, "On-Device AI unavailable")
            }
        }
    }

    static func resolveRule(_ raw: String, in rules: [FilterRule]) -> String? {
        let wanted = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty, wanted != "none" else { return nil }
        let enabled = rules.filter(\.enabled)
        if let exact = enabled.first(where: { $0.title.lowercased() == wanted }) {
            return exact.title
        }
        if wanted.count >= 8,
           let close = enabled.first(where: { $0.title.lowercased().hasPrefix(wanted) || wanted.hasPrefix($0.title.lowercased()) }) {
            return close.title
        }
        return nil
    }

    public static func finalize(
        shouldFilter: Bool,
        matchedRule: String,
        reason: String,
        confidence: Int,
        rules: [FilterRule],
        engine: String,
        latencyMs: Int = 0,
        traceNote: String = "",
        hasCustomNote: Bool = false,
        isAlwaysAllowedWithNote: Bool = false
    ) -> ClassificationResult {
        let conf = min(100, max(50, confidence))
        let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard shouldFilter else {
            return ClassificationResult(
                shouldFilter: false,
                matchedRule: nil,
                reason: cleanReason.isEmpty ? "Direct message" : cleanReason,
                confidence: conf,
                engineUsed: engine,
                latencyMs: latencyMs,
                traceNote: traceNote
            )
        }
        if isAlwaysAllowedWithNote {
            let literal = matchedRule.trimmingCharacters(in: .whitespacesAndNewlines)
            guard literal.caseInsensitiveCompare("Custom User Note") == .orderedSame else {
                return ClassificationResult(
                    shouldFilter: false,
                    matchedRule: nil,
                    reason: "Kept by Always Allow / Smart Note",
                    confidence: conf,
                    engineUsed: engine,
                    latencyMs: latencyMs,
                    traceNote: traceNote
                )
            }
        }
        guard let rule = resolveRule(matchedRule, in: rules) ?? (hasCustomNote ? "Custom User Note" : nil) else {
            return ClassificationResult(
                shouldFilter: false,
                matchedRule: nil,
                reason: "Kept: no enabled rule matched",
                confidence: conf,
                engineUsed: engine,
                latencyMs: latencyMs,
                traceNote: traceNote
            )
        }
        guard conf >= minFilterConfidence else {
            return ClassificationResult(
                shouldFilter: false,
                matchedRule: nil,
                reason: "Kept: low confidence (\(conf)%) for \(rule)",
                confidence: conf,
                engineUsed: engine,
                latencyMs: latencyMs,
                traceNote: traceNote
            )
        }
        return ClassificationResult(
            shouldFilter: true,
            matchedRule: rule,
            reason: cleanReason.isEmpty ? "Matched filter rule" : cleanReason,
            confidence: conf,
            engineUsed: engine,
            latencyMs: latencyMs,
            traceNote: traceNote
        )
    }

    public func classify(message: IncomingMessage, settings: FilterSettings) async throws -> ClassificationResult {
        if let bypassReason = PromptBuilder.shouldBypass(message: message, settings: settings) {
            return ClassificationResult(
                shouldFilter: false,
                matchedRule: nil,
                reason: bypassReason,
                confidence: 100,
                engineUsed: "Rule Bypass",
                latencyMs: 0,
                traceNote: "Bypassed AI deterministically: \(bypassReason)"
            )
        }

        if let autoFilterReason = PromptBuilder.shouldAutoFilter(message: message, settings: settings) {
            return ClassificationResult(
                shouldFilter: true,
                matchedRule: "Trained Filter",
                reason: autoFilterReason,
                confidence: 100,
                engineUsed: "Trained Rule",
                latencyMs: 0,
                traceNote: "Matched trained repeat-filter rule (\(autoFilterReason))"
            )
        }

        let enabledRules = settings.rules.filter(\.enabled)
        guard !enabledRules.isEmpty else {
            return ClassificationResult(
                shouldFilter: false,
                matchedRule: nil,
                reason: "No active filter rules",
                confidence: 100,
                engineUsed: "Rule Bypass",
                latencyMs: 0
            )
        }

        let activeNote = PromptBuilder.matchingSenderNote(for: message.senderEmail, in: settings.senderNotes)
        // Claude R1: explicit "Filter after" picker only (no text guessing), after bypass/trained rules,
        // and never for protected subjects (receipts, shipping, codes, security, replies) or replied-to threads.
        if let activeNote, let maxDays = PromptBuilder.effectiveRetentionDays(activeNote),
           !message.wasRepliedTo, !PromptBuilder.hasAgeProtectedSubject(message.subject) {
            let ageDays = max(0, Int(Date().timeIntervalSince(message.receivedAt) / 86400))
            if ageDays > maxDays {
                return ClassificationResult(
                    shouldFilter: true,
                    matchedRule: "Smart Note age limit",
                    reason: "Older than \(maxDays)-day Smart Note limit (\(ageDays) days old)",
                    confidence: 95,
                    engineUsed: "AI + Note",
                    latencyMs: 0,
                    traceNote: "Smart Note Filter after: \(maxDays)d"
                )
            }
        }
        let isNuanced = PromptBuilder.isNuancedSender(message.senderEmail, settings: settings)
        if isNuanced && activeNote == nil && message.snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ClassificationResult(
                shouldFilter: false,
                matchedRule: nil,
                reason: "Kept: body unavailable for nuanced sender",
                confidence: 100,
                engineUsed: "Rule Bypass",
                latencyMs: 0,
                traceNote: "Skipped subject-only filter because full body was not readable"
            )
        }

        let isAlwaysAllowed = PromptBuilder.isInAlwaysAllow(message.senderEmail, settings: settings)
        let ageDays = max(0, Int(Date().timeIntervalSince(message.receivedAt) / 86400))
        let withinRetentionWindow = activeNote
            .flatMap(PromptBuilder.effectiveRetentionDays)
            .map { $0 > 0 && ageDays <= $0 } ?? false
        let isAlwaysAllowedWithNote = (isAlwaysAllowed && activeNote != nil) || withinRetentionWindow
        let noteAllowsFilter = activeNote.map(PromptBuilder.noteHasFilterIntent) ?? false

        let instructions = PromptBuilder.buildInstructions(
            rules: settings.rules,
            trainedExamples: settings.trainedExamples,
            forSender: message.senderEmail,
            subject: message.subject,
            nuancedDomains: settings.nuancedDomains,
            senderNote: activeNote,
            isAlwaysAllowed: isAlwaysAllowed || withinRetentionWindow
        )
        let prompt = PromptBuilder.buildUserPrompt(message: message)
        let engineTag = (activeNote != nil || isNuanced) ? "AI + Note" : "Apple Intelligence"
        let traceNote = activeNote.map { "Applied your Smart Note for \($0.displayName.isEmpty ? $0.sender : $0.displayName)" }
            ?? (isNuanced ? "Applied Nuanced Domain guard (Subject + Body)" : "")

        let availability = Self.availabilitySummary()
        if availability.available {
            let startTime = ContinuousClock.now
            do {
                let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
                let session = LanguageModelSession(model: model, instructions: instructions)
                let response = try await session.respond(
                    to: prompt,
                    generating: ModelVerdict.self,
                    options: GenerationOptions(sampling: .greedy)
                )
                let v = response.content
                return Self.finalize(
                    shouldFilter: v.shouldFilter,
                    matchedRule: v.matchedRule,
                    reason: v.reason,
                    confidence: v.confidence,
                    rules: settings.rules,
                    engine: engineTag,
                    latencyMs: Self.elapsedMs(since: startTime),
                    traceNote: traceNote,
                    hasCustomNote: noteAllowsFilter,
                    isAlwaysAllowedWithNote: isAlwaysAllowedWithNote
                )
            } catch let error as LanguageModelSession.GenerationError {
                switch error {
                case .exceededContextWindowSize:
                    var slim = message
                    slim.snippet = PromptBuilder.truncateSnippet(message.snippet, limit: 300)
                    let slimInstructions = PromptBuilder.buildInstructions(
                        rules: settings.rules,
                        trainedExamples: [],
                        forSender: message.senderEmail,
                        subject: message.subject,
                        nuancedDomains: settings.nuancedDomains,
                        senderNote: activeNote,
                        isAlwaysAllowed: isAlwaysAllowed || withinRetentionWindow
                    )
                    let slimSession = LanguageModelSession(
                        model: SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations),
                        instructions: slimInstructions
                    )
                    if let r = try? await slimSession.respond(
                        to: PromptBuilder.buildUserPrompt(message: slim),
                        generating: ModelVerdict.self,
                        options: GenerationOptions(sampling: .greedy)
                    ) {
                        let v = r.content
                        return Self.finalize(
                            shouldFilter: v.shouldFilter,
                            matchedRule: v.matchedRule,
                            reason: v.reason,
                            confidence: v.confidence,
                            rules: settings.rules,
                            engine: engineTag,
                            latencyMs: Self.elapsedMs(since: startTime),
                            traceNote: traceNote.isEmpty ? "Retried with slim prompt" : traceNote,
                            hasCustomNote: noteAllowsFilter,
                            isAlwaysAllowedWithNote: isAlwaysAllowedWithNote
                        )
                    }
                    return Self.kept("Kept (prompt too long for on-device model)", latencyMs: Self.elapsedMs(since: startTime))
                case .rateLimited, .concurrentRequests, .assetsUnavailable:
                    throw AIClassifierError.retryLater("On-device model busy (\(Self.kind(error)))")
                case .guardrailViolation, .refusal:
                    if settings.ollamaFallbackEnabled {
                        return try await classifyWithLocalOllama(
                            instructions: instructions,
                            prompt: prompt,
                            modelName: settings.ollamaModel,
                            rules: settings.rules,
                            traceNote: traceNote,
                            hasCustomNote: noteAllowsFilter,
                            isAlwaysAllowedWithNote: isAlwaysAllowedWithNote
                        )
                    }
                    return Self.kept("Kept (on-device model declined)", latencyMs: Self.elapsedMs(since: startTime), traceNote: "error=guardrail")
                default:
                    if settings.ollamaFallbackEnabled {
                        return try await classifyWithLocalOllama(
                            instructions: instructions,
                            prompt: prompt,
                            modelName: settings.ollamaModel,
                            rules: settings.rules,
                            traceNote: traceNote,
                            hasCustomNote: noteAllowsFilter,
                            isAlwaysAllowedWithNote: isAlwaysAllowedWithNote
                        )
                    }
                    return Self.kept("Kept (on-device model error: \(Self.kind(error)))", latencyMs: Self.elapsedMs(since: startTime), traceNote: "error=\(Self.kind(error))")
                }
            } catch {
                if settings.ollamaFallbackEnabled {
                    return try await classifyWithLocalOllama(
                        instructions: instructions,
                        prompt: prompt,
                        modelName: settings.ollamaModel,
                        rules: settings.rules,
                        traceNote: traceNote
                    )
                }
                return Self.kept("Kept (on-device model skipped)", latencyMs: Self.elapsedMs(since: startTime))
            }
        } else if settings.ollamaFallbackEnabled {
            return try await classifyWithLocalOllama(
                instructions: instructions,
                prompt: prompt,
                modelName: settings.ollamaModel,
                rules: settings.rules,
                traceNote: traceNote,
                hasCustomNote: noteAllowsFilter,
                isAlwaysAllowedWithNote: isAlwaysAllowedWithNote
            )
        } else {
            throw AIClassifierError.retryLater(availability.label)
        }
    }

    private static func kept(_ reason: String, latencyMs: Int = 0, traceNote: String = "") -> ClassificationResult {
        ClassificationResult(
            shouldFilter: false,
            matchedRule: nil,
            reason: reason,
            confidence: 50,
            engineUsed: "Apple Intelligence",
            latencyMs: latencyMs,
            traceNote: traceNote
        )
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let elapsed = ContinuousClock.now - start
        let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
        return max(1, Int(ms))
    }

    private static func kind(_ error: LanguageModelSession.GenerationError) -> String {
        switch error {
        case .exceededContextWindowSize: return "context"
        case .assetsUnavailable: return "assets"
        case .guardrailViolation: return "guardrail"
        case .rateLimited: return "rate-limited"
        case .concurrentRequests: return "concurrent"
        case .refusal: return "refusal"
        default: return "other"
        }
    }

    public static func isObviouslyRemoteName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return n.contains("cloud") || n.contains("://") || n.contains("@")
    }

    private func ensureLocalOllamaModel(_ name: String, session: URLSession) async throws {
        if let cached = await Self.localModelCache.get(name) {
            if cached { return }
            throw AIClassifierError.ollamaFailed("Ollama model \(name) is not local — refused")
        }
        guard !Self.isObviouslyRemoteName(name) else {
            await Self.localModelCache.set(name, false)
            throw AIClassifierError.ollamaFailed("Ollama model \(name) is not local — refused")
        }
        guard let showURL = URL(string: "http://127.0.0.1:11434/api/show") else {
            throw AIClassifierError.ollamaFailed("Invalid local Ollama URL")
        }
        var req = URLRequest(url: showURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 5
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": name])
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIClassifierError.ollamaFailed("Ollama model \(name) not found locally")
        }
        let remote = obj["remote_host"] != nil || obj["remote_model"] != nil
        await Self.localModelCache.set(name, !remote)
        if remote {
            throw AIClassifierError.ollamaFailed("Ollama model \(name) runs in the cloud — refused")
        }
    }

    private func classifyWithLocalOllama(
        instructions: String,
        prompt: String,
        modelName: String,
        rules: [FilterRule],
        traceNote: String,
        hasCustomNote: Bool = false,
        isAlwaysAllowedWithNote: Bool = false
    ) async throws -> ClassificationResult {
        guard let url = URL(string: "http://127.0.0.1:11434/api/chat") else {
            throw AIClassifierError.ollamaFailed("Invalid local Ollama URL")
        }

        let session = URLSession(configuration: .ephemeral)
        try await ensureLocalOllamaModel(modelName, session: session)

        let startTime = ContinuousClock.now
        let systemText = instructions + "\nReturn JSON only with keys: reason (string), matchedRule (string), shouldFilter (bool), confidence (int 50..100)."
        let payload: [String: Any] = [
            "model": modelName,
            "stream": false,
            "format": "json",
            "options": ["temperature": 0],
            "messages": [
                ["role": "system", "content": systemText],
                ["role": "user", "content": prompt],
            ],
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AIClassifierError.ollamaFailed("Local Ollama returned an error")
        }

        guard let top = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = top["message"] as? [String: Any],
              let content = msg["content"] as? String,
              let contentData = content.data(using: .utf8),
              let parsed = try JSONSerialization.jsonObject(with: contentData) as? [String: Any] else {
            throw AIClassifierError.ollamaFailed("Could not parse local Ollama JSON")
        }

        let shouldFilter = parsed["shouldFilter"] as? Bool ?? false
        let matchedRule = (parsed["matchedRule"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let reason = (parsed["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Local Ollama classification"
        let confidence = min(100, max(50, parsed["confidence"] as? Int ?? 75))

        return Self.finalize(
            shouldFilter: shouldFilter,
            matchedRule: matchedRule,
            reason: reason,
            confidence: confidence,
            rules: rules,
            engine: "Local Ollama",
            latencyMs: Self.elapsedMs(since: startTime),
            traceNote: traceNote,
            hasCustomNote: hasCustomNote,
            isAlwaysAllowedWithNote: isAlwaysAllowedWithNote
        )
    }
}
