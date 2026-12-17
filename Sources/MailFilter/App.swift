import AppKit
import MailFilterCore
import MailFilterEngine
import ServiceManagement
import SwiftUI

extension EnvironmentValues {
    @Entry var uiFontSize: Double = 15.0
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appRun: RunLog?
    private var isDuplicateInstance = false

    func applicationWillTerminate(_ notification: Notification) {
        guard !isDuplicateInstance else { return }
        Engine.shared.flushStateSync()
        Engine.shared.clearExtensionHeartbeat()
        appRun?.finish("quit")
        FilterStore().flushLogs()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            let myPID = ProcessInfo.processInfo.processIdentifier
            if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: { $0.processIdentifier != myPID }) {
                isDuplicateInstance = true
                FilterStore().appendLog("WARN  duplicate MailFilter instance exiting (pid \(myPID))")
                NSApp.terminate(nil)
                return
            }
        }
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        appRun = RunLog("app \(v)", store: FilterStore())
        NSApp.setActivationPolicy(.regular)
        Task { @MainActor in
            Notifications.shared.start()
            Engine.shared.onKeptNotification = { decision in
                Notifications.shared.notifyKept(decision: decision)
            }
            Engine.shared.start()
            Updates.shared.start()
            if !UserDefaults.standard.bool(forKey: "loginItemRegistered") {
                do {
                    try SMAppService.mainApp.register()
                    UserDefaults.standard.set(true, forKey: "loginItemRegistered")
                } catch {
                    FilterStore().appendLog("WARN  login item registration: \(error.localizedDescription)")
                }
            }
            Engine.shared.refreshLaunchAtLoginStatus()
            if Engine.shared.accounts.isEmpty {
                await Engine.shared.refreshAccountsFromMail()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in NSApp.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
            }
        }
        NSApp.activate()
        return true
    }
}

@main
struct MailFilterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var engine = Engine.shared
    @AppStorage("uiFontSize") private var textSize: Double = 15.0

    var body: some Scene {
        Window("MailFilter", id: "main") {
            MainWindowView(engine: engine, textSize: $textSize)
                .environment(\.uiFontSize, textSize)
                .frame(minWidth: 640, minHeight: 520)
                .onAppear {
                    Updates.shared.checkIfStale()
                }
        }
        .defaultSize(width: 1060, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Updates.shared.checkManually()
                }
                Text(AppVersion.label)
            }
            CommandMenu("Mail") {
                Button("Scan Now") {
                    Task { await engine.scanNow(manual: true) }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(engine.isScanning)

                Button("Rescan Recent Inbox") {
                    Task { await engine.rescanRecent() }
                }
                .disabled(engine.isScanning)

                Button("Catch Up Last 7 Days") {
                    Task { await engine.catchUpMissedMail(days: 7) }
                }
                .disabled(engine.isScanning)

                Divider()

                Button(engine.paused ? "Resume Auto-Check" : "Pause Auto-Check") {
                    engine.togglePaused()
                }
            }
            CommandMenu("View") {
                Button("Larger Text") {
                    textSize = min(22.0, textSize + 1.0)
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("Smaller Text") {
                    textSize = max(13.0, textSize - 1.0)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("Default Text Size") {
                    textSize = 15.0
                }
                .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}

/// 1.5.19: "Version 1.5.19 (202612041510)" shown under Check for Updates.
enum AppVersion {
    static var label: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "Version \(v) (\(b))"
    }
}
