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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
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
        if renderDirectory == nil { model.shutdown() }
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: s) else { return }
        model.handle(url: url)
    }
}
