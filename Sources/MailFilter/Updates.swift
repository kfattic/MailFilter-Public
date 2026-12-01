import AppKit
import MailFilterCore
import MailFilterEngine
import Sparkle

@MainActor
final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()
    private var controller: SPUStandardUpdaterController?

    func start() {
        guard Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil,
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
        if u.canCheckForUpdates && !u.sessionInProgress {
            u.checkForUpdatesInBackground()
        }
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

    func checkIfStale() {
        guard let u = controller?.updater, u.canCheckForUpdates, !u.sessionInProgress else { return }
        if let last = u.lastUpdateCheckDate, Date().timeIntervalSince(last) < 15 * 60 { return }
        u.checkForUpdatesInBackground()
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        FilterStore().appendLog("UPDATE \(item.displayVersionString) available")
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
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
}
