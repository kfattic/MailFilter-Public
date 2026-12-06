import Foundation

public final class FilterStore: Sendable {
    public static let maxLogBytes: UInt64 = 5 * 1024 * 1024
    private static let logQueue = DispatchQueue(label: "io.github.kfattic.mailfilter.log")
    private static let saveQueue = DispatchQueue(label: "io.github.kfattic.mailfilter.save")

    public let baseDirectory: URL
    public let stateURL: URL
    public let logURL: URL

    public init(baseDirectory: URL? = nil) {
        let dir: URL
        if let baseDirectory {
            dir = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            dir = appSupport.appendingPathComponent("MailFilter", isDirectory: true)
        }
        self.baseDirectory = dir
        self.stateURL = dir.appendingPathComponent("state.json")
        self.logURL = dir.appendingPathComponent("actions.log")
    }

    public func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    public func load() -> PersistedState {
        do {
            try ensureDirectory()
            guard FileManager.default.fileExists(atPath: stateURL.path) else {
                return PersistedState()
            }
            let data = try Data(contentsOf: stateURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let strict = try? decoder.decode(PersistedState.self, from: data) {
                return strict
            }
            backupUnreadableState()
            let lossy = try decoder.decode(LossyPersistedState.self, from: data)
            appendLog("WARN  state.json partly unreadable; salvaged settings=\(lossy.settings != nil) decisions=\(lossy.decisions.count)")
            return PersistedState(
                settings: lossy.settings ?? FilterSettings(),
                decisions: lossy.decisions,
                seenMessageIDs: lossy.seenMessageIDs,
                lastScanDate: lossy.lastScanDate
            )
        } catch {
            backupUnreadableState()
            appendLog("WARN  failed to load state.json (backup kept): \(error.localizedDescription)")
            return PersistedState()
        }
    }

    public func save(_ state: PersistedState) throws {
        try ensureDirectory()
        var trimmed = state
        if trimmed.decisions.count > 2000 {
            trimmed.decisions = Array(trimmed.decisions.prefix(2000))
        }
        if trimmed.seenMessageIDs.count > 5000 {
            trimmed.seenMessageIDs = Array(trimmed.seenMessageIDs.suffix(5000))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(trimmed)
        try data.write(to: stateURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
    }

    public func saveAsync(_ state: PersistedState) {
        Self.saveQueue.async {
            do {
                try self.save(state)
            } catch {
                self.appendLog("ERROR save state: \(error.localizedDescription)")
            }
        }
    }

    public func saveSync(_ state: PersistedState) {
        Self.saveQueue.sync {
            do {
                try self.save(state)
            } catch {
                self.appendLog("ERROR save state: \(error.localizedDescription)")
            }
        }
    }

    public func flushLogs() {
        Self.logQueue.sync {}
    }

    public func appendLog(_ line: String) {
        let stamp = Self.timestampFormatter.string(from: Date())
        guard let data = "\(stamp)  \(line)\n".data(using: .utf8) else { return }
        let logURL = self.logURL
        let baseDirectory = self.baseDirectory
        Self.logQueue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
            if let attrs = try? fm.attributesOfItem(atPath: logURL.path),
               let size = attrs[.size] as? UInt64,
               size > Self.maxLogBytes {
                let previous = baseDirectory.appendingPathComponent("actions.1.log")
                try? fm.removeItem(at: previous)
                try? fm.moveItem(at: logURL, to: previous)
            }
            if !fm.fileExists(atPath: logURL.path) {
                fm.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    public func flushLogsForTesting() {
        Self.logQueue.sync {}
    }

    private func backupUnreadableState() {
        let stamp = Self.timestampFormatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backup = baseDirectory.appendingPathComponent("state.unreadable-\(stamp).json")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try? FileManager.default.copyItem(at: stateURL, to: backup)
        }
    }

    // 18h: ISO8601DateFormatter is thread-safe (Apple docs); only formatted here, never reconfigured.
    nonisolated(unsafe) private static let timestampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

private struct LossyPersistedState: Decodable {
    var settings: FilterSettings?
    var decisions: [FilterDecision]
    var seenMessageIDs: [String]
    var lastScanDate: Date?

    enum CodingKeys: String, CodingKey {
        case settings, decisions, seenMessageIDs, lastScanDate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try? c.decode(FilterSettings.self, forKey: .settings)
        decisions = ((try? c.decode([Lossy<FilterDecision>].self, forKey: .decisions)) ?? []).compactMap(\.value)
        seenMessageIDs = (try? c.decode([String].self, forKey: .seenMessageIDs)) ?? []
        lastScanDate = try? c.decode(Date.self, forKey: .lastScanDate)
    }
}
