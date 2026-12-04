import Contacts
import Foundation

public struct ContactEntry: Identifiable, Hashable, Sendable {
    public var id: String { email }
    public let email: String
    public let displayName: String
    public let organization: String
    /// Company card OR a card with no person name.
    public let isOrganizationCard: Bool
    /// 1.5.16: the card is explicitly a Company card in Contacts (not just nameless).
    public let isCompanyType: Bool

    public init(email: String, displayName: String, organization: String, isOrganizationCard: Bool, isCompanyType: Bool = false) {
        self.email = email
        self.displayName = displayName
        self.organization = organization
        self.isOrganizationCard = isOrganizationCard
        self.isCompanyType = isCompanyType
    }
}

/// In-memory set of known correspondents (Contacts + recent Sent recipients). Never leaves the Mac.
public actor KnownSenders {
    public private(set) var addresses: Set<String> = []
    public private(set) var builtAt: Date?

    public init() {}

    public func contains(_ email: String) -> Bool {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !clean.isEmpty && addresses.contains(clean)
    }

    public func snapshot() -> Set<String> {
        addresses
    }

    public func count() -> Int {
        addresses.count
    }

    public func rebuild(sentRecipients: [String], excludedEmails: Set<String> = []) async {
        var set = Set(
            sentRecipients
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && $0.contains("@") }
        )
        set.formUnion(Self.contactEmails())
        if !excludedEmails.isEmpty {
            let excludedLower = Set(excludedEmails.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            set.subtract(excludedLower)
        }
        addresses = set
        builtAt = Date()
    }

    public static func requestContactsAccessIfNeeded() async -> Bool {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            let store = CNContactStore()
            return (try? await store.requestAccess(for: .contacts)) ?? false
        default:
            return false
        }
    }

    public static func contactEntries() -> [ContactEntry] {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return [] }
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactTypeKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        let req = CNContactFetchRequest(keysToFetch: keys)
        var byEmail: [String: ContactEntry] = [:]
        try? store.enumerateContacts(with: req) { contact, _ in
            let given = contact.givenName.trimmingCharacters(in: .whitespacesAndNewlines)
            let family = contact.familyName.trimmingCharacters(in: .whitespacesAndNewlines)
            let org = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
            let fullName = "\(given) \(family)".trimmingCharacters(in: .whitespaces)
            let isOrg = (contact.contactType == .organization) || fullName.isEmpty
            let display = fullName.isEmpty ? (org.isEmpty ? "(No Name)" : org) : fullName

            for item in contact.emailAddresses {
                let email = (item.value as String)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                guard !email.isEmpty, email.contains("@") else { continue }
                if byEmail[email] == nil {
                    byEmail[email] = ContactEntry(
                        email: email,
                        displayName: display,
                        organization: org,
                        isOrganizationCard: isOrg,
                        isCompanyType: contact.contactType == .organization
                    )
                }
            }
        }
        return byEmail.values.sorted { $0.email < $1.email }
    }

    public static func contactEmails() -> Set<String> {
        Set(contactEntries().map(\.email))
    }
}
