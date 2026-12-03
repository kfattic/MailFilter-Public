import Foundation
import FoundationModels

public struct ContactAuditResult: Identifiable, Hashable, Sendable {
    public var id: String { entry.email }
    public let entry: ContactEntry
    public let isSuspect: Bool
    public let reason: String

    public init(entry: ContactEntry, isSuspect: Bool, reason: String) {
        self.entry = entry
        self.isSuspect = isSuspect
        self.reason = reason
    }
}

@available(macOS 26.0, *)
@Generable
struct ContactVerdictItem {
    @Guide(description: "Exact email address from the input list")
    var email: String

    @Guide(description: "true if company, brand, service, role, or automated address rather than a real human person")
    var isCompanyOrAutomated: Bool

    @Guide(description: "Short 3-6 word reason")
    var reason: String
}

@available(macOS 26.0, *)
@Generable
struct ContactVerdictBatch {
    var items: [ContactVerdictItem]
}

public enum ContactAuditor {
    private static let automatedPrefixes: Set<String> = [
        "noreply", "no-reply", "donotreply", "do-not-reply", "info", "support",
        "help", "helpdesk", "sales", "marketing", "newsletter", "newsletters",
        "news", "promo", "promos", "offers", "deals", "billing", "orders",
        "order", "receipts", "invoice", "invoices", "notifications", "notify",
        "alerts", "alert", "updates", "update", "hello", "hi", "contact",
        "team", "admin", "service", "services", "customerservice", "care",
        "feedback", "reservations", "booking", "bookings", "events", "tickets",
        "membership", "members", "store", "shop", "press", "media", "privacy",
        "security", "accounts", "account", "postmaster", "mailer-daemon",
    ]

    public static func preScreen(_ entry: ContactEntry) -> (isSuspect: Bool, reason: String)? {
        let local = entry.email.split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
        let compact = local
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        if automatedPrefixes.contains(local) || automatedPrefixes.contains(compact)
            || local.hasPrefix("noreply") || local.hasPrefix("no-reply") || local.hasPrefix("donotreply") {
            return (true, "Automated or role address")
        }
        if entry.isOrganizationCard {
            return (true, "Company or nameless contact card")
        }
        return nil
    }

    public static func audit(
        entries: [ContactEntry],
        batchSize: Int = 15,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> [ContactAuditResult] {
        guard !entries.isEmpty else { return [] }
        let total = entries.count
        var results: [ContactAuditResult] = []
        results.reserveCapacity(total)

        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        let aiAvailable: Bool
        if case .available = model.availability {
            aiAvailable = true
        } else {
            aiAvailable = false
        }

        let instructions = """
        You are auditing a user's Apple Contacts list to separate real human people from companies, brands, stores, newsletters, or automated/service accounts.
        Look closely at BOTH the email address itself (local-part and domain) and the contact name/organization.
        Flag isCompanyOrAutomated = true whenever the email address does not look like an individual human person (for example: company support/info/sales/billing/orders/news/noreply addresses, brand/store accounts, or non-person commercial addresses).
        Keep isCompanyOrAutomated = false for real human people — especially personal email providers (gmail, icloud, me, yahoo, outlook) and .edu/.gov addresses with human names.
        Return one item for every input email with the exact email string.
        """

        var index = 0
        while index < total {
            let end = min(total, index + max(1, batchSize))
            let slice = Array(entries[index..<end])

            var byEmail: [String: ContactVerdictItem] = [:]
            if aiAvailable {
                let lines = slice.enumerated().map { idx, e in
                    let orgNote = e.organization.isEmpty ? "" : " | Org: \(e.organization)"
                    let cardNote = e.isOrganizationCard ? " [CompanyCard]" : ""
                    return "\(idx + 1). \(e.email) | Name: \(e.displayName)\(orgNote)\(cardNote)"
                }.joined(separator: "\n")

                let prompt = "Classify each contact:\n\(lines)"
                let session = LanguageModelSession(model: model, instructions: instructions)
                if let response = try? await session.respond(
                    to: prompt,
                    generating: ContactVerdictBatch.self,
                    options: GenerationOptions(sampling: .greedy)
                ) {
                    for item in response.content.items {
                        let key = item.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        byEmail[key] = item
                    }
                }
            }

            for entry in slice {
                if let pre = preScreen(entry), pre.isSuspect {
                    results.append(ContactAuditResult(entry: entry, isSuspect: true, reason: pre.reason))
                } else if let verdict = byEmail[entry.email] {
                    let cleanReason = verdict.reason.trimmingCharacters(in: .whitespacesAndNewlines)
                    results.append(ContactAuditResult(
                        entry: entry,
                        isSuspect: verdict.isCompanyOrAutomated,
                        reason: cleanReason.isEmpty ? (verdict.isCompanyOrAutomated ? "Company or non-person" : "Personal contact") : cleanReason
                    ))
                } else {
                    results.append(ContactAuditResult(entry: entry, isSuspect: false, reason: "Personal contact"))
                }
            }

            index = end
            onProgress?(index, total)
        }

        return results.sorted { lhs, rhs in
            if lhs.isSuspect != rhs.isSuspect { return lhs.isSuspect && !rhs.isSuspect }
            return lhs.entry.email < rhs.entry.email
        }
    }
}
