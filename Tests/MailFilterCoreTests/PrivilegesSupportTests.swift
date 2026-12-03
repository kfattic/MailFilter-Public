import Darwin
import Foundation
import Testing
@testable import MailFilterCore

@Suite("PrivilegesSupport")
struct PrivilegesSupportTests {
    @Test("canUserWrite evaluates live UID/GID permission bits accurately")
    func canUserWriteMatrix() {
        let gids: Set<gid_t> = [20, 80]

        // Root always writes
        #expect(PrivilegesSupport.canUserWrite(mode: 0o000, ownerUID: 501, groupGID: 80, uid: 0, liveGIDs: []))

        // Owner writable
        #expect(PrivilegesSupport.canUserWrite(mode: 0o755, ownerUID: 502, groupGID: 80, uid: 502, liveGIDs: []))
        #expect(!PrivilegesSupport.canUserWrite(mode: 0o555, ownerUID: 502, groupGID: 20, uid: 502, liveGIDs: []))

        // Group writable when live GIDs include group
        #expect(PrivilegesSupport.canUserWrite(mode: 0o775, ownerUID: 0, groupGID: 80, uid: 502, liveGIDs: gids))
        // Stale/absent group -> denied even if process previously had it
        #expect(!PrivilegesSupport.canUserWrite(mode: 0o775, ownerUID: 0, groupGID: 80, uid: 502, liveGIDs: [20]))

        // World writable
        #expect(PrivilegesSupport.canUserWrite(mode: 0o777, ownerUID: 0, groupGID: 0, uid: 502, liveGIDs: []))
        #expect(!PrivilegesSupport.canUserWrite(mode: 0o755, ownerUID: 0, groupGID: 0, uid: 502, liveGIDs: gids))
    }

    @Test("PrivilegesPolicy respects EnforcePrivileges and LimitToUser")
    func policyEvaluation() {
        let userEnforced = PrivilegesSupport.PrivilegesPolicy.evaluate(
            enforcePrivileges: "user",
            limitToUser: nil,
            currentUsername: "alice",
            reasonMinLength: nil,
            reasonMaxLength: nil
        )
        #expect(!userEnforced.allowElevation)

        let noneEnforced = PrivilegesSupport.PrivilegesPolicy.evaluate(
            enforcePrivileges: "NONE",
            limitToUser: nil,
            currentUsername: "alice",
            reasonMinLength: nil,
            reasonMaxLength: nil
        )
        #expect(!noneEnforced.allowElevation)

        let adminEnforced = PrivilegesSupport.PrivilegesPolicy.evaluate(
            enforcePrivileges: "admin",
            limitToUser: nil,
            currentUsername: "alice",
            reasonMinLength: 12,
            reasonMaxLength: 80
        )
        #expect(adminEnforced.allowElevation)
        #expect(adminEnforced.reasonMinLength == 12)
        #expect(adminEnforced.reasonMaxLength == 80)

        let singleMismatch = PrivilegesSupport.PrivilegesPolicy.evaluate(
            enforcePrivileges: nil,
            limitToUser: "bob",
            currentUsername: "alice",
            reasonMinLength: nil,
            reasonMaxLength: nil
        )
        #expect(!singleMismatch.allowElevation)

        let listMatch = PrivilegesSupport.PrivilegesPolicy.evaluate(
            enforcePrivileges: nil,
            limitToUser: ["bob", "Alice"],
            currentUsername: "alice",
            reasonMinLength: nil,
            reasonMaxLength: nil
        )
        #expect(listMatch.allowElevation)

        let listMismatch = PrivilegesSupport.PrivilegesPolicy.evaluate(
            enforcePrivileges: nil,
            limitToUser: ["bob", "carol"],
            currentUsername: "alice",
            reasonMinLength: nil,
            reasonMaxLength: nil
        )
        #expect(!listMismatch.allowElevation)
    }

    @Test("buildReason enforces ReasonMinLength and ReasonMaxLength bounds")
    func buildReasonBounds() {
        let standard = PrivilegesSupport.buildReason(version: "1.5.3", minLength: 10, maxLength: 100)
        #expect(standard == "Install MailFilter 1.5.3 update")
        #expect(standard.count >= 10)
        #expect(standard.count <= 100)

        let padded = PrivilegesSupport.buildReason(version: "1.5.3", minLength: 60, maxLength: 100)
        #expect(padded.count >= 60)
        #expect(padded.count <= 100)

        let clamped = PrivilegesSupport.buildReason(version: "1.5.3", minLength: 10, maxLength: 20)
        #expect(clamped.count == 20)
    }
}
