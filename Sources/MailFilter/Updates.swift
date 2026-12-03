import AppKit
import MailFilterCore
import MailFilterEngine
import Sparkle

@MainActor
final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()
    private var controller: SPUStandardUpdaterController?
    private var observers: [NSObjectProtocol] = []
    private nonisolated let elevationLock = NSLock()
    private nonisolated(unsafe) var elevationGroup: DispatchGroup?
    private nonisolated(unsafe) var elevationAttemptedForVersion: String?

    func start() {
        guard controller == nil,
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil,
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }

        let c = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        let u = c.updater
        u.automaticallyChecksForUpdates = true
        u.automaticallyDownloadsUpdates = false
        u.updateCheckInterval = 4 * 3600
        u.sendsSystemProfile = false

        do {
            try u.start()
        } catch {
            FilterStore().appendLog("FAIL  updater did not start: \(error.localizedDescription)")
            return
        }
        controller = c
        installContinuousCheckObservers()
        restartMailIfPendingAfterUpdate()
        if u.canCheckForUpdates && !u.sessionInProgress {
            u.checkForUpdatesInBackground()
        }
    }

    nonisolated private static var shouldRestartMailAfterUpdate: Bool {
        UserDefaults.standard.object(forKey: "restartMailAfterUpdate") as? Bool ?? true
    }

    private func restartMailIfPendingAfterUpdate() {
        let pendingKey = "pendingMailRestartAfterUpdate"
        guard UserDefaults.standard.bool(forKey: pendingKey) else { return }
        UserDefaults.standard.removeObject(forKey: pendingKey)
        guard Self.shouldRestartMailAfterUpdate else { return }

        Task { @MainActor in
            guard let mailApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").first else {
                return
            }
            mailApp.terminate()
            for _ in 0..<16 {
                if mailApp.isTerminated { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard mailApp.isTerminated else {
                FilterStore().appendLog("WARN  Apple Mail did not quit in time after update")
                return
            }
            let mailURL = URL(fileURLWithPath: "/System/Applications/Mail.app")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: mailURL, configuration: config)
            FilterStore().appendLog("UPDATE restarted Apple Mail to reload MailKit extension")
        }
    }

    private func installContinuousCheckObservers() {
        guard observers.isEmpty else { return }
        let activeObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.checkIfStale(minInterval: 60 * 60)
            }
        }
        let wakeObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                self?.checkIfStale(minInterval: 30 * 60)
            }
        }
        observers = [activeObs, wakeObs]
    }

    func checkManually() {
        guard let c = controller else {
            let alert = NSAlert()
            alert.messageText = "Updates aren't set up in this build"
            alert.runModal()
            return
        }
        NSApp.activate()
        c.checkForUpdates(nil)
    }

    func checkIfStale(minInterval: TimeInterval = 15 * 60) {
        guard let u = controller?.updater, u.canCheckForUpdates, !u.sessionInProgress else { return }
        if let last = u.lastUpdateCheckDate, Date().timeIntervalSince(last) < minInterval { return }
        u.checkForUpdatesInBackground()
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        FilterStore().appendLog("UPDATE \(item.displayVersionString) available")
    }

    // Only elevate when the user chooses Install, and check live groups rather than stale process access().
    nonisolated func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        guard choice == .install else { return }
        beginElevationIfNeeded(version: updateItem.displayVersionString)
        waitForElevation(timeout: 60)
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        if Self.shouldRestartMailAfterUpdate,
           NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").first != nil {
            UserDefaults.standard.set(true, forKey: "pendingMailRestartAfterUpdate")
        }
        beginElevationIfNeeded(version: item.displayVersionString)
        waitForElevation(timeout: 60)
        Self.flushOnMain()
    }

    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        Self.flushOnMain()
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        FilterStore().appendLog("UPDATE check: \(error.localizedDescription)")
    }

    nonisolated private static func flushOnMain() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { Engine.shared.flushStateSync() }
        } else {
            DispatchQueue.main.sync { MainActor.assumeIsolated { Engine.shared.flushStateSync() } }
        }
    }

    nonisolated private func beginElevationIfNeeded(version: String) {
        elevationLock.lock()
        if elevationAttemptedForVersion == version {
            elevationLock.unlock()
            return
        }
        elevationAttemptedForVersion = version
        let group = DispatchGroup()
        group.enter()
        elevationGroup = group
        elevationLock.unlock()

        let hintURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "corp.sap.privileges")
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            PrivilegesSupport.attemptPrivilegesElevation(
                version: version,
                privilegesAppURL: hintURL
            ) { message in
                FilterStore().appendLog(message)
            }
        }
    }

    nonisolated private func waitForElevation(timeout: TimeInterval = 60) {
        elevationLock.lock()
        let group = elevationGroup
        elevationLock.unlock()
        guard let group else { return }

        if Thread.isMainThread {
            let deadline = Date().addingTimeInterval(timeout)
            while group.wait(timeout: .now()) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
        } else {
            _ = group.wait(timeout: .now() + timeout)
        }
    }
}
