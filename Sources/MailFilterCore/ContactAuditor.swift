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

    /// 1.5.16: personal mailbox providers and home internet providers. An address here is a person
    /// unless its local part is a role/automated name. (Before 1.5.16 nameless yahoo/twc/insight cards were flagged.)
    static let personalProviderDomains: Set<String> = [
        "gmail.com", "googlemail.com", "yahoo.com", "ymail.com", "rocketmail.com", "aol.com", "aim.com",
        "hotmail.com", "outlook.com", "live.com", "msn.com", "icloud.com", "me.com", "mac.com",
        "protonmail.com", "proton.me", "pm.me", "gmx.com", "gmx.net", "mail.com", "zoho.com",
        "fastmail.com", "hey.com", "att.net", "sbcglobal.net", "bellsouth.net", "pacbell.net",
        "ameritech.net", "swbell.net", "flash.net", "prodigy.net", "comcast.net", "xfinity.com",
        "verizon.net", "charter.net", "spectrum.net", "twc.com", "rr.com", "roadrunner.com",
        "insightbb.com", "cox.net", "earthlink.net", "mindspring.com", "juno.com", "netzero.net",
        "netzero.com", "windstream.net", "frontier.com", "frontiernet.net", "centurylink.net",
        "centurytel.net", "embarqmail.com", "q.com", "qwest.net", "optonline.net", "optimum.net",
        "suddenlink.net", "mediacombb.net", "wowway.com", "bresnan.net", "cableone.net",
        "btinternet.com", "sky.com", "shaw.ca", "rogers.com", "sympatico.ca", "telus.net",
    ]

    /// Subdomains used by bulk/marketing senders (email.brand.com, e.brand.com, news.brand.com…).
    static let bulkSubdomains: Set<String> = [
        "email", "e", "em", "mail", "mailer", "news", "newsletter", "mkt", "mktg", "marketing",
        "info", "reply", "replies", "bounce", "send", "mg", "promo", "offers", "notify", "notifications",
    ]

    public static func isPersonalProvider(_ domain: String) -> Bool {
        let d = domain.lowercased()
        if personalProviderDomains.contains(d) { return true }
        // Regional/ISP families: yahoo.co.uk, kc.rr.com, insight.rr.com, …
        if d.hasPrefix("yahoo.") || d.hasSuffix(".rr.com") || d.hasSuffix(".twc.com") { return true }
        return false
    }

    /// The local part contains a 3+ letter word from the person's name (jane.doe, jdoe, doe123 → "Jane Doe").
    static func addressMatchesName(_ local: String, name: String) -> Bool {
        let tokens = name.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count >= 3 }
        return tokens.contains { local.contains($0) }
    }

    /// Decides what it can without the AI. `isSuspect == false` results are final "safe" answers.
    public static func preScreen(_ entry: ContactEntry, sentTo: Set<String> = []) -> (isSuspect: Bool, reason: String)? {
        let parts = entry.email.lowercased().split(separator: "@", maxSplits: 1).map(String.init)
        let local = parts.first ?? ""
        let domain = parts.count > 1 ? parts[1] : ""
        let compact = local
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        if automatedPrefixes.contains(local) || automatedPrefixes.contains(compact)
            || local.hasPrefix("noreply") || local.hasPrefix("no-reply") || local.hasPrefix("donotreply") {
            return (true, "Automated or role address")
        }
        let labels = domain.split(separator: ".").map(String.init)
        // 1.5.20 C1b: name match first, and schools/governments use mail./email. for real people.
        if !entry.isOrganizationCard, addressMatchesName(local, name: entry.displayName) {
            return (false, "Address matches their name")
        }
        let isInstitution = domain.hasSuffix(".edu") || domain.hasSuffix(".gov") || domain.contains(".ac.") || domain.contains(".edu.")
        if !isInstitution, labels.count >= 3, let first = labels.first, bulkSubdomains.contains(first) {
            return (true, "Bulk-mail domain")
        }
        if sentTo.contains(entry.email.lowercased()) {
            return (false, "You've emailed them")
        }
        if isPersonalProvider(domain) {
            return (false, "Personal email (\(domain))")
        }
        if entry.isCompanyType {
            return (true, "Company contact card")
        }
        if !entry.isOrganizationCard, addressMatchesName(local, name: entry.displayName) {
            return (false, "Address matches their name")
        }
        return nil
    }

    public static func audit(
        entries: [ContactEntry],
        sentTo: Set<String> = [],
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
        Flag isCompanyOrAutomated = true ONLY when the address clearly belongs to a business, brand, store, service, department or automated system (for example: support, billing, orders, newsletters, a shop's or company's general mailbox).
        Answer false for anything that could be a person: a first name, last name, initials, nickname or name with numbers in the address, at any domain — including work, school (.edu), government (.gov) and small-business domains. A person who works at a company is still a person.
        Internet and email providers (Yahoo, AOL, Gmail, Outlook, iCloud, AT&T, Comcast, Spectrum/TWC, Insight, Charter, Cox, Verizon, BellSouth, EarthLink and similar) are personal email: answer false.
        If you are not sure, answer false.
        Return one item for every input email with the exact email string.
        """

        var decided: [ContactAuditResult] = []
        var undecided: [ContactEntry] = []
        for entry in entries {
            if let pre = preScreen(entry, sentTo: sentTo) {
                decided.append(ContactAuditResult(entry: entry, isSuspect: pre.isSuspect, reason: pre.reason))
            } else {
                undecided.append(entry)
            }
        }
        results.append(contentsOf: decided)
        onProgress?(decided.count, total)

        var index = 0
        while index < undecided.count {
            let end = min(undecided.count, index + max(1, batchSize))
            let slice = Array(undecided[index..<end])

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
                if let verdict = byEmail[entry.email] {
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
            onProgress?(decided.count + index, total)
        }

        return results.sorted { lhs, rhs in
            if lhs.isSuspect != rhs.isSuspect { return lhs.isSuspect && !rhs.isSuspect }
            return lhs.entry.email < rhs.entry.email
        }
    }
}
