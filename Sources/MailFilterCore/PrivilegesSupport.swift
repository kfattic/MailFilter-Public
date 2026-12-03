import Darwin
import Foundation

public enum PrivilegesSupport {
    public enum ElevationOutcome: Equatable, Sendable {
        case alreadyWritable
        case privilegesNotInstalled
        case blockedByPolicy(String)
        case cliNotFound
        case elevated
        case notElevated(exitCode: Int32)
    }

    public struct PrivilegesPolicy: Equatable, Sendable {
        public let allowElevation: Bool
        public let blockReason: String?
        public let reasonMinLength: Int
        public let reasonMaxLength: Int

        public init(
            allowElevation: Bool,
            blockReason: String? = nil,
            reasonMinLength: Int = 10,
            reasonMaxLength: Int = 100
        ) {
            self.allowElevation = allowElevation
            self.blockReason = blockReason
            self.reasonMinLength = reasonMinLength
            self.reasonMaxLength = reasonMaxLength
        }

        public static func evaluate(
            enforcePrivileges: String?,
            limitToUser: Any?,
            currentUsername: String,
            reasonMinLength: Int?,
            reasonMaxLength: Int?
        ) -> PrivilegesPolicy {
            let minLen = max(0, reasonMinLength ?? 10)
            let rawMax = reasonMaxLength ?? 100
            let maxLen = rawMax > 0 ? min(rawMax, 100) : 100

            if let enforce = enforcePrivileges?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               enforce == "user" || enforce == "none" {
                return PrivilegesPolicy(
                    allowElevation: false,
                    blockReason: "EnforcePrivileges=\(enforce)",
                    reasonMinLength: minLen,
                    reasonMaxLength: maxLen
                )
            }

            let allowedUsers: [String]
            if let single = limitToUser as? String {
                let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
                allowedUsers = trimmed.isEmpty ? [] : [trimmed]
            } else if let list = limitToUser as? [String] {
                allowedUsers = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            } else {
                allowedUsers = []
            }

            if !allowedUsers.isEmpty {
                let me = currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                let permitted = allowedUsers.contains { $0.caseInsensitiveCompare(me) == .orderedSame }
                if !permitted {
                    return PrivilegesPolicy(
                        allowElevation: false,
                        blockReason: "LimitToUser",
                        reasonMinLength: minLen,
                        reasonMaxLength: maxLen
                    )
                }
            }

            return PrivilegesPolicy(
                allowElevation: true,
                blockReason: nil,
                reasonMinLength: minLen,
                reasonMaxLength: maxLen
            )
        }

        public static func fromManagedDefaults(
            suiteName: String = "corp.sap.privileges",
            currentUsername: String = NSUserName()
        ) -> PrivilegesPolicy {
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                return PrivilegesPolicy(allowElevation: true)
            }
            let enforce = defaults.string(forKey: "EnforcePrivileges")
            let limit = defaults.object(forKey: "LimitToUser")
            let minLen = defaults.object(forKey: "ReasonMinLength") as? Int
            let maxLen = defaults.object(forKey: "ReasonMaxLength") as? Int
            return evaluate(
                enforcePrivileges: enforce,
                limitToUser: limit,
                currentUsername: currentUsername,
                reasonMinLength: minLen,
                reasonMaxLength: maxLen
            )
        }
    }

    public static func buildReason(version: String, minLength: Int = 10, maxLength: Int = 100) -> String {
        var reason = "Install MailFilter \(version) update"
        if reason.count < minLength {
            reason = "Install MailFilter \(version) application update via Sparkle"
        }
        while reason.count < minLength {
            reason += " (user initiated)"
        }
        let cap = maxLength > 0 ? min(maxLength, 100) : 100
        if reason.count > cap {
            reason = String(reason.prefix(cap))
        }
        return reason
    }

    public static func liveGroupIDs(username: String = NSUserName()) -> Set<gid_t> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/id")
        proc.arguments = ["-G", username]
        proc.standardInput = FileHandle.nullDevice
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                if let text = String(data: data, encoding: .utf8) {
                    let parsed = Set(text.split(whereSeparator: { $0.isWhitespace }).compactMap { gid_t($0) })
                    if !parsed.isEmpty {
                        return parsed
                    }
                }
            }
        } catch {
            // Fall through to process-level getgroups().
        }
        var count = getgroups(0, nil)
        guard count > 0 else { return [] }
        var buffer = [gid_t](repeating: 0, count: Int(count))
        count = getgroups(count, &buffer)
        guard count > 0 else { return [] }
        return Set(buffer.prefix(Int(count)))
    }

    public static func canUserWrite(
        mode: mode_t,
        ownerUID: uid_t,
        groupGID: gid_t,
        uid: uid_t,
        liveGIDs: Set<gid_t>
    ) -> Bool {
        if uid == 0 { return true }
        if ownerUID == uid && (mode & S_IWUSR) != 0 { return true }
        if liveGIDs.contains(groupGID) && (mode & S_IWGRP) != 0 { return true }
        if (mode & S_IWOTH) != 0 { return true }
        return false
    }

    public static func canWritePathLive(
        _ path: String,
        uid: uid_t = geteuid(),
        liveGIDs: Set<gid_t>? = nil
    ) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        let gids = liveGIDs ?? Self.liveGroupIDs()
        return canUserWrite(mode: st.st_mode, ownerUID: st.st_uid, groupGID: st.st_gid, uid: uid, liveGIDs: gids)
    }

    public static func canWriteInstallLocationLive(appURL: URL = Bundle.main.bundleURL) -> Bool {
        let gids = liveGroupIDs()
        let uid = geteuid()
        return canWritePathLive(appURL.deletingLastPathComponent().path, uid: uid, liveGIDs: gids)
            && canWritePathLive(appURL.path, uid: uid, liveGIDs: gids)
    }

    public static func locatePrivilegesApp(hintURL: URL? = nil) -> URL? {
        let fm = FileManager.default
        let primary = URL(fileURLWithPath: "/Applications/Privileges.app")
        if fm.fileExists(atPath: primary.path) {
            return primary
        }
        if let hintURL, fm.fileExists(atPath: hintURL.path) {
            return hintURL
        }
        return nil
    }

    public static func locatePrivilegesCLI(in appURL: URL) -> URL? {
        let fm = FileManager.default
        let candidates = [
            appURL.appendingPathComponent("Contents/MacOS/PrivilegesCLI"),
            appURL.appendingPathComponent("Contents/Resources/PrivilegesCLI"),
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    @discardableResult
    public static func attemptPrivilegesElevation(
        version: String,
        appURL: URL = Bundle.main.bundleURL,
        privilegesAppURL: URL? = nil,
        log: ((String) -> Void)? = nil
    ) -> ElevationOutcome {
        if canWriteInstallLocationLive(appURL: appURL) {
            return .alreadyWritable
        }
        guard let privApp = locatePrivilegesApp(hintURL: privilegesAppURL) else {
            return .privilegesNotInstalled
        }
        let policy = PrivilegesPolicy.fromManagedDefaults()
        if !policy.allowElevation {
            let reason = policy.blockReason ?? "policy"
            log?("UPDATE Privileges skipped (\(reason))")
            return .blockedByPolicy(reason)
        }
        guard let cli = locatePrivilegesCLI(in: privApp) else {
            log?("UPDATE PrivilegesCLI not found")
            return .cliNotFound
        }

        let reason = buildReason(
            version: version,
            minLength: policy.reasonMinLength,
            maxLength: policy.reasonMaxLength
        )
        let proc = Process()
        proc.executableURL = cli
        proc.arguments = ["--add", "--reason", reason]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()

        do {
            try proc.run()
        } catch {
            log?("WARN  PrivilegesCLI failed: \(error.localizedDescription)")
            return .notElevated(exitCode: -1)
        }

        let deadline = Date().addingTimeInterval(60)
        while proc.isRunning && Date() < deadline {
            usleep(100_000)
        }
        if proc.isRunning {
            proc.terminate()
            proc.waitUntilExit()
            log?("WARN  PrivilegesCLI timed out after 60s")
            return .notElevated(exitCode: proc.terminationStatus)
        }

        let code = proc.terminationStatus
        if code == 0 {
            for _ in 0..<10 where !canWriteInstallLocationLive(appURL: appURL) {
                usleep(500_000)
            }
        }

        let writable = canWriteInstallLocationLive(appURL: appURL)
        log?("UPDATE PrivilegesCLI exit=\(code) writable=\(writable)")
        return writable ? .elevated : .notElevated(exitCode: code)
    }
}
