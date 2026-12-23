import Foundation
import ServiceManagement

@MainActor
public enum LoginStartup {
    public static let key = "ClipShelfDidConfigureLogin"
    public static var failure: String?

    public static func configure() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        do {
            try apply(defaults: .standard, status: SMAppService.mainApp.status) {
                try SMAppService.mainApp.register()
            }
        } catch {
            failure = "Launch at Login failed. Retry using the checkbox. " + error.localizedDescription
        }
    }

    public static func apply(defaults: UserDefaults, status: SMAppService.Status,
                             register: () throws -> Void) throws {
        guard !defaults.bool(forKey: key) else { return }
        if status != .enabled && status != .requiresApproval { try register() }
        defaults.set(true, forKey: key)
    }
}
