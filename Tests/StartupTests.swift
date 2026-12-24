import Foundation
import ServiceManagement

@main @MainActor
struct StartupTests {
    // Never register test binaries or modify the tester's login items.
    private final class LoginItem: LoginItemService {
        var status: SMAppService.Status = .notRegistered
        var registrations = 0
        var removals = 0
        var fail = false
        func register() throws {
            registrations += 1
            if fail { throw CocoaError(.fileWriteNoPermission) }
            status = .enabled
        }
        func unregister() throws {
            removals += 1
            status = .notRegistered
        }
    }

    static func main() throws {
        let suite = "LaunchPad.StartupTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let installed = URL(fileURLWithPath: "/Applications/LaunchPad.app")
        let local = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/LaunchPad.app")
        let image = URL(fileURLWithPath: "/Volumes/LaunchPad/LaunchPad.app")
        let dev = URL(fileURLWithPath: "/tmp/build/LaunchPad.app")
        let lookalike = URL(fileURLWithPath: "/Applications-Backup/LaunchPad.app")
        precondition(Startup.isInstalled(installed) && Startup.isInstalled(local))
        for url in [image, dev, lookalike] { precondition(!Startup.isInstalled(url)) }

        func fresh() -> LoginItem {
            defaults.removePersistentDomain(forName: suite)
            return LoginItem()
        }
        func launch(_ service: LoginItem, _ url: URL, existing: Bool = false) throws -> Startup {
            let startup = Startup(defaults: defaults, service: service)
            try startup.prepare(appURL: url, hasExistingLayout: existing)
            return startup
        }

        let first = fresh()
        let setup = try launch(first, installed)
        precondition(setup.pinchEnabled && first.registrations == 1 && first.status == .enabled)
        _ = try launch(first, installed, existing: true)
        precondition(first.registrations == 1)
        setup.pinchEnabled = false
        try setup.setLoginEnabled(false)
        let next = try launch(first, installed, existing: true)
        precondition(!next.pinchEnabled && first.status == .notRegistered && first.removals == 1)
        precondition(first.registrations == 1)
        try next.setLoginEnabled(true)
        precondition(first.status == .enabled && first.registrations == 2)
        first.status = .notRegistered // User removed the login item in System Settings.
        _ = try launch(first, installed)
        precondition(first.registrations == 2 && first.status == .notRegistered)

        let preview = fresh()
        let trial = try launch(preview, image)
        precondition(trial.pinchEnabled && preview.registrations == 0)
        trial.pinchEnabled = false
        let moved = try launch(preview, local, existing: true)
        precondition(!moved.pinchEnabled && preview.registrations == 1)

        for status in [SMAppService.Status.requiresApproval, .enabled, .notFound] {
            let service = fresh()
            service.status = status
            _ = try launch(service, installed)
            precondition(service.status == status && service.registrations == 0 && service.removals == 0)
            if status != .notFound {
                service.status = .notRegistered
                _ = try launch(service, installed)
                precondition(service.registrations == 0)
            }
        }
        let retry = fresh()
        retry.fail = true
        do {
            _ = try launch(retry, installed)
            fatalError("Expected registration failure")
        } catch let error as CocoaError { precondition(error.code == .fileWriteNoPermission) }
        retry.fail = false
        let recovered = try launch(retry, installed, existing: true)
        precondition(recovered.pinchEnabled && retry.registrations == 2 && retry.status == .enabled)

        for preference in [nil, false, true] as [Bool?] {
            let previous = fresh()
            if let preference { defaults.set(preference, forKey: "pinchEnabled") }
            let updated = try launch(previous, installed, existing: true)
            precondition(updated.pinchEnabled == (preference ?? false))
            precondition(previous.registrations == 0 && previous.removals == 0)
        }
        let returning = fresh()
        defaults.set(Date(), forKey: "lastChecked")
        let existing = try launch(returning, installed)
        precondition(!existing.pinchEnabled && returning.registrations == 0)
        print("Fresh installs, first login registration, opt-outs, previews and upgrades passed.")
    }
}
