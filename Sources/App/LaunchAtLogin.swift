import Foundation
import ServiceManagement

/// The real login item: Plateau's own app bundle, registered with `SMAppService.mainApp`.
@MainActor
final class SystemLoginItem: LoginItemControl {
    var state: LoginItemState { Self.state(for: SMAppService.mainApp.status) }

    /// `.notFound` is also what macOS answers for an app that was never registered (seen on macOS 27.3), so
    /// it counts as off: the switch has to work the first time. If registering fails, that error is shown.
    static func state(for status: SMAppService.Status) -> LoginItemState {
        switch status {
        case .enabled: return .on
        case .notRegistered, .notFound: return .off
        case .requiresApproval: return .needsApproval
        @unknown default: return .unavailable("macOS reported a login-item status Plateau doesn't know.")
        }
    }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}
