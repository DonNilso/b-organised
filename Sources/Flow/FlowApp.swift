import SwiftUI
import AppKit

@main
struct FlowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = TaskStore.shared

    var body: some Scene {
        Window(Brand.name, id: "main") {
            MainWindow().environmentObject(store)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 680)
        .commands {
            CommandGroup(replacing: .appInfo) { AboutButton() }
        }

        Window("About \(Brand.name)", id: "about") {
            AboutView().environmentObject(store)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        Settings { SettingsView().environmentObject(store) }
    }
}

/// "About …" in the app menu opens our own About window.
private struct AboutButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("About \(Brand.name)") {
            openWindow(id: "about")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var locked = false

    /// The focus timer stops while the Mac sleeps or the screen is locked, and resumes when you're back.
    private func watchAway() {
        let ws = NSWorkspace.shared.notificationCenter
        let dn = DistributedNotificationCenter.default()
        let away: (Notification) -> Void = { _ in MainActor.assumeIsolated { TaskStore.shared.away() } }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: away)
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: away)
        dn.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] n in
            self?.locked = true; away(n)
        }
        dn.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.locked = false
            MainActor.assumeIsolated { TaskStore.shared.back() }
        }
        let wake: (Notification) -> Void = { [weak self] _ in
            guard self?.locked != true else { return }   // still locked: wait for the unlock
            MainActor.assumeIsolated { TaskStore.shared.back() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: wake)
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: wake)
    }

    /// Opening the app again (Finder, Spotlight) shows the full window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { WindowOpener.show() }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)       // in the Dock and ⌘Tab, so you can switch to it
        NSApp.activate(ignoringOtherApps: true)   // bring the window to the front on launch
        MainActor.assumeIsolated {
            HotKey.register { CapturePanel.shared.show() }   // ⌥Space
            NotchPanel.shared.start()
            DropPanel.shared.start()          // the menu bar icon and its dropdown from the notch
        }
        watchAway()
        // Blocks websites if a focus session is still running, or clears a block left behind.
        MainActor.assumeIsolated { SiteBlock.apply() }
        Task { await TaskStore.shared.refresh() }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { await TaskStore.shared.refresh() }
        }
    }

    /// Quitting lifts the website block; it comes back at launch if the session is still running.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { SiteBlock.unblockNow() }
    }
}
