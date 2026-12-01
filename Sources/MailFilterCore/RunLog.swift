import Foundation

/// Writes "<name> started HH:MM:SS" on creation and "<name> finished HH:MM:SS (total N min S s) — <outcome>" once on finish().
public final class RunLog: @unchecked Sendable {
    private let store: FilterStore
    private let name: String
    private let start = Date()
    private let lock = NSLock()
    private var finished = false

    public init(_ name: String, store: FilterStore) {
        self.store = store
        self.name = name
        store.appendLog("RUN   \(name) started \(Self.hms(start))")
    }

    public func finish(_ outcome: String) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()

        let end = Date()
        let secs = max(0, Int(end.timeIntervalSince(start)))
        store.appendLog("RUN   \(name) finished \(Self.hms(end)) (total \(secs / 60) min \(secs % 60) s) — \(outcome)")
    }

    static func hms(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}
