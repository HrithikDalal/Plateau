import Foundation
import ServiceManagement

/// The real login item: Plateau's own app bundle, registered with `SMAppService.mainApp`.
@MainActor
final class SystemLoginItem: LoginItemControl {
    var state: LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .notRegistered: return .off
        case .requiresApproval: return .needsApproval
        case .notFound: return .unavailable("macOS can't find Plateau's app bundle to register it.")
        @unknown default: return .unavailable("macOS reported a login-item status Plateau doesn't know.")
        }
    }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}
