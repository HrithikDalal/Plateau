import AppKit
import SwiftUI

/// Opens the dashboard from AppKit code. The menu-bar label registers SwiftUI's `openWindow` here when
/// it appears, since the right-click menu below has no SwiftUI environment of its own.
@MainActor
enum DashboardOpener {
    static var open: ((DashboardPage?) -> Void)?
}

/// The menu shown on a right-click (or Control-click) on the menu-bar icon: the charge, the battery
/// actions the popover offers, and About, Dashboard, Settings and Quit. A left click still opens the popover.
///
/// SwiftUI's `MenuBarExtra` has no right-click menu, so a local event monitor catches clicks on the
/// status item's own window. Nothing here changes how the popover opens.
@MainActor
final class MenuBarMenu: NSObject {
    private let model: AppModel
    private var monitor: Any?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self, let window = event.window, Self.isStatusItemWindow(window) else { return event }
            let wantsMenu = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            guard wantsMenu, let view = window.contentView else { return event }
            self.show(in: view)
            return nil
        }
    }

    /// The menu bar's item windows are of this private class; the popover's window is not.
    static func isStatusItemWindow(_ window: NSWindow) -> Bool {
        String(describing: type(of: window)) == "NSStatusBarWindow"
    }

    private func show(in view: NSView) {
        let menu = buildMenu()
        let below = NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4)
        menu.popUp(positioning: nil, at: below, in: view)
    }

    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let s = model.snapshot {
            let status = NSMenuItem(title: "\(s.percent)%, \(model.reasonLine.lowercasedFirst)", action: nil, keyEquivalent: "")
            status.isEnabled = false
            menu.addItem(status)
        }
        if model.isPureSimulation {
            let sim = NSMenuItem(title: "Simulation, with no real battery control", action: nil, keyEquivalent: "")
            sim.isEnabled = false
            menu.addItem(sim)
        }
        menu.addItem(.separator())
        for q in model.quickItems {
            let item = ActionItem(title: q.title) { [weak self] in self?.model.run(q.action) }
            item.isEnabled = q.disabledReason == nil
            item.toolTip = q.disabledReason
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem(title: "About Plateau") { AboutPlateau.show() })
        menu.addItem(ActionItem(title: "Open Dashboard") { DashboardOpener.open?(nil) })
        menu.addItem(ActionItem(title: "Settings…", key: ",") { DashboardOpener.open?(.settings) })
        menu.addItem(.separator())
        menu.addItem(ActionItem(title: "Quit Plateau", key: "q") { NSApp.terminate(nil) })
        return menu
    }
}

/// A menu item that runs a closure.
private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}
