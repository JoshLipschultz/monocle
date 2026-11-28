import Foundation
import ServiceManagement

enum LaunchAtLoginState: Equatable {
    case enabled
    case disabled
    /// Registered, but the user has to allow it in System Settings > General > Login Items & Extensions.
    case requiresApproval
    /// Cannot be offered (the text says why); the checkbox is disabled.
    case unavailable(String)
}

/// "Launch at login" as the General tab sees it. The real implementation
/// registers the app as a login item; tests pass a fake.
@MainActor
protocol LaunchAtLoginService: AnyObject {
    var state: LaunchAtLoginState { get }
    /// Throws with a message fit to show under the checkbox.
    func setEnabled(_ enabled: Bool) throws
}

struct LaunchAtLoginError: Error, Equatable, CustomStringConvertible {
    var description: String
}

/// The login item of the app itself (`SMAppService.mainApp`). Nothing here
/// runs until the General tab is shown in the real window: constructing it
/// touches nothing.
@MainActor
final class SystemLaunchAtLogin: LaunchAtLoginService {
    static let notAnAppMessage = "Available when Monocle runs as an app from the Applications folder."
    static let approvalMessage = "Allow Monocle under System Settings > General > Login Items & Extensions."

    private let bundleURL: URL

    init(bundleURL: URL = Bundle.main.bundleURL) {
        self.bundleURL = bundleURL
    }

    var state: LaunchAtLoginState {
        // A bare executable (a development build) cannot be a login item.
        guard bundleURL.pathExtension == "app" else { return .unavailable(SystemLaunchAtLogin.notAnAppMessage) }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .disabled
        @unknown default: return .disabled
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            throw LaunchAtLoginError(description: enabled
                ? "Monocle could not be added to the login items: \(error.localizedDescription)"
                : "Monocle could not be removed from the login items: \(error.localizedDescription)")
        }
    }
}
