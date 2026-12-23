import Foundation
import ServiceManagement

@main struct LoginCheck {
    @MainActor static func main() throws {
        let name = UUID().uuidString
        guard let defaults = UserDefaults(suiteName: name) else { fatalError("No test suite") }
        defer { defaults.removePersistentDomain(forName: name) }
        var registrations = 0
        for status: SMAppService.Status in [.enabled, .requiresApproval] {
            defaults.removeObject(forKey: LoginStartup.key)
            try LoginStartup.apply(defaults: defaults, status: status) { registrations += 1 }
            precondition(defaults.bool(forKey: LoginStartup.key) && registrations == 0)
        }
        defaults.removeObject(forKey: LoginStartup.key)
        enum Failure: Error { case registration }
        do {
            try LoginStartup.apply(defaults: defaults, status: .notRegistered) { throw Failure.registration }
        } catch Failure.registration { }
        precondition(!defaults.bool(forKey: LoginStartup.key))
        for _ in 0..<2 {
            try LoginStartup.apply(defaults: defaults, status: .notRegistered) { registrations += 1 }
        }
        precondition(registrations == 1)
        print("Login preference checks passed")
    }
}
