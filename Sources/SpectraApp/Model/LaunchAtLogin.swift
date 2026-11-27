import Foundation
import ServiceManagement

/// Launch at login through Service Management (AGENTS.md section 66).
///
/// `SMAppService.mainApp` is the supported mechanism on macOS 13 and later. Nothing here
/// touches login item plists or shell startup files.
enum LaunchAtLogin {

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Returns nil on success, or a message explaining why it did not work.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> String? {
        do {
            if enabled {
                // Registering an unsigned app fails; report it rather than silently
                // leaving the toggle on.
                try SMAppService.mainApp.register()
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static var statusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled: "Enabled"
        case .notRegistered: "Not enabled"
        case .requiresApproval: "Waiting for approval in System Settings, Login Items"
        case .notFound: "Not available for this build"
        @unknown default: "Unknown"
        }
    }
}
