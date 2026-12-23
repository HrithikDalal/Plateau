import Foundation

/// Opening Plateau at login, through macOS's own login items (System Settings → General → Login
/// Items). The app's implementation uses `SMAppService.mainApp`; tests use a fake. Turning it on or
/// off is a change to the user's system settings, so it only ever happens when the user flips the switch.
public enum LoginItemState: Equatable, Sendable {
    case on
    case off
    /// Registered, but the user has to allow it in System Settings → General → Login Items.
    case needsApproval
    /// Can't be used here; the text says why.
    case unavailable(String)
}

@MainActor
public protocol LoginItemControl: AnyObject {
    var state: LoginItemState { get }
    func register() throws
    func unregister() throws
}
