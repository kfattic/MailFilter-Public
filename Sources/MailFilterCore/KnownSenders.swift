import Contacts
import Foundation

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

    public func rebuild(sentRecipients: [String]) async {
        var set = Set(
            sentRecipients
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && $0.contains("@") }
        )
        set.formUnion(Self.contactEmails())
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

    public static func contactEmails() -> Set<String> {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return [] }
        let store = CNContactStore()
        let req = CNContactFetchRequest(keysToFetch: [CNContactEmailAddressesKey as CNKeyDescriptor])
        var out = Set<String>()
        try? store.enumerateContacts(with: req) { contact, _ in
            for item in contact.emailAddresses {
                let email = (item.value as String)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if !email.isEmpty && email.contains("@") {
                    out.insert(email)
                }
            }
        }
        return out
    }
}
