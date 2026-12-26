import AppKit
import SwiftUI

@main
struct PlateauApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PopoverView().environment(delegate.model)
        } label: {
            MenuBarLabel().environment(delegate.model)
        }
        .menuBarExtraStyle(.window)

        Window("Plateau", id: "dashboard") {
            DashboardView().environment(delegate.model)
        }
        .defaultSize(width: 1040, height: 760)
        .commands { PlateauCommands() }
    }
}

/// ⌘, opens Settings and ⌘Q quits while the dashboard is in front. The popover has its own buttons
/// with the same shortcuts, since a menu-bar app has no menu bar of its own most of the time.
struct PlateauCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openDashboard(openWindow, page: .settings) }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .appTermination) {
            Button("Quit Plateau") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    private let renderDirectory: String?
    private var menuBarMenu: MenuBarMenu?
    private var termSource: DispatchSourceSignal?
    private var isSecondCopy = false

    override init() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-snapshots"), i + 1 < args.count {
            renderDirectory = args[i + 1]
        } else {
            renderDirectory = nil
        }
        let simulationOnly = args.contains("--simulation-only") || renderDirectory != nil
        model = AppModel(launchMode: simulationOnly ? .simulationOnly : .normal, persist: renderDirectory == nil)
        super.init()
    }

    /// A Plateau opened before this one, from another folder (macOS itself keeps to one per folder). Two would
    /// overwrite each other's settings, run every task twice and switch the charger back and forth.
    private static func copyAlreadyOpen() -> NSRunningApplication? {
        let me = NSRunningApplication.current
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            $0.processIdentifier != me.processIdentifier && !$0.isTerminated
                && ($0.launchDate ?? .distantPast, $0.processIdentifier) < (me.launchDate ?? .now, me.processIdentifier)
        }
    }

    /// Waits for a copy that's quitting. False if it's still open after three seconds: then it isn't quitting.
    private static func hasQuit(_ other: NSRunningApplication) -> Bool {
        for _ in 0..<30 {
            if kill(other.processIdentifier, 0) != 0 { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    /// Before launching ends, or macOS drops the link that opened Plateau.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    /// Opened again while it runs: shows the dashboard. With the menu bar full, its item can be out of reach.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !isSecondCopy { DashboardOpener.open?(nil) }
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if model.launchMode == .normal, let other = Self.copyAlreadyOpen(), Self.hasQuit(other) {
            model.load()    // again: it saved its last changes after this one had read them
        } else if model.launchMode == .normal, let other = Self.copyAlreadyOpen() {
            isSecondCopy = true     // nothing is saved or sent to the helper on the way out
            let alert = NSAlert()
            alert.messageText = "Plateau is already open"
            alert.informativeText = "It's running from \(other.bundleURL?.path ?? "another folder"). To use this copy instead, quit that one, then open this one again."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        if let dir = renderDirectory {
            SnapshotRenderer.renderAll(model: model, to: dir)
            NSApp.terminate(nil)
            return
        }
        ForegroundNotificationPresenter.install()
        model.start()
        // SIGTERM (kill, logout scripts) quits like ⌘Q, so the helper gets "back to normal" and state is saved.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { NSApp.terminate(nil) }
        term.resume()
        termSource = term
        let menu = MenuBarMenu(model: model)
        menu.install()
        menuBarMenu = menu
    }

    func applicationWillTerminate(_ notification: Notification) {
        if renderDirectory == nil && !isSecondCopy { model.shutdown() }
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: s) else { return }
        model.openLink(url)
    }
}
