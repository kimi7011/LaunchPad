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
        let legacy = suite + ".legacy"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            defaults.removePersistentDomain(forName: legacy)
        }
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
            try startup.prepare(appURL: url, layout: existing ? .launchPad : .none, legacyDomain: legacy)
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

        // The old icon setting alone can identify a returning 2.0.0 user.
        let early = fresh()
        defaults.set(true, forKey: "rocket")
        let upgraded = try launch(early, installed)
        precondition(!upgraded.pinchEnabled && early.registrations == 0)
        precondition(defaults.object(forKey: "rocket") == nil)

        // Upgrades must retire the icon override even after first-run setup finished.
        for enabled in [true, false] {
            let previous = fresh()
            defaults.set(false, forKey: "initialLoginRegistrationPending")
            defaults.set(enabled, forKey: "rocket")
            defaults.set(true, forKey: "hideDockIcon")
            defaults.set(true, forKey: "recentDock")
            _ = try launch(previous, installed, existing: true)
            precondition(defaults.object(forKey: "rocket") == nil, "Obsolete Dock icon preference survived upgrade")
            precondition(defaults.bool(forKey: "hideDockIcon") && defaults.bool(forKey: "recentDock"))
            precondition(previous.registrations == 0 && previous.removals == 0)
        }

        let old: [String: Any] = ["columns": 9, "rows": 4, "hotCorner": 3, "shortcut": 5,
                                  "hideDockIcon": true, "hideMenuBarIcon": false, "fourFingerPinch": true,
                                  "disableUpdateChecks": true, "lastChecked": Date(), "skippedVersion": "2.0.2",
                                  "folders": ["/tmp"], "initialLoginRegistrationPending": true]
        defaults.setPersistentDomain(old, forName: legacy)
        let service = fresh()
        let migrated = try launch(service, installed)
        precondition(migrated.pinchEnabled && defaults.integer(forKey: "fingers") == 3)
        precondition(service.registrations == 0 && service.removals == 0)
        precondition(defaults.integer(forKey: "shortcut") == 6 && defaults.integer(forKey: "hotCorner") == 3)
        precondition(defaults.integer(forKey: "columns") == 9 && defaults.integer(forKey: "rows") == 4)
        precondition(defaults.bool(forKey: "hideDockIcon") && !defaults.bool(forKey: "hideMenuBarIcon"))
        precondition(defaults.bool(forKey: "disableUpdateChecks"))
        for key in ["fourFingerPinch", "lastChecked", "skippedVersion", "folders"] {
            precondition(defaults.object(forKey: key) == nil)
        }
        migrated.pinchEnabled = false
        defaults.set(7, forKey: "columns")
        _ = try launch(service, installed)
        precondition(!migrated.pinchEnabled && defaults.integer(forKey: "columns") == 7)
        precondition(defaults.persistentDomain(forName: legacy)?["columns"] as? Int == 9)

        // Existing 2.0.0 and 2.0.1 users keep their own explicit and implicit settings.
        let current = fresh()
        let currentSetup = try launch(current, installed, existing: true)
        precondition(!currentSetup.pinchEnabled && defaults.object(forKey: "columns") == nil)
        let prior = fresh()
        defaults.set(false, forKey: "initialLoginRegistrationPending")
        let priorSetup = try launch(prior, installed)
        precondition(priorSetup.pinchEnabled && defaults.object(forKey: "fingers") == nil)
        precondition(defaults.object(forKey: "shortcut") == nil && prior.registrations == 0)
        let custom = fresh()
        defaults.set(5, forKey: "shortcut")
        _ = try launch(custom, installed)
        precondition(defaults.integer(forKey: "shortcut") == 5 && custom.registrations == 0)

        defaults.setPersistentDomain(["columns": 1, "rows": 99, "hotCorner": -1, "shortcut": 4,
                                      "fourFingerPinch": false], forName: legacy)
        let optedOut = fresh()
        let disabled = try launch(optedOut, installed)
        precondition(!disabled.pinchEnabled && optedOut.registrations == 0)
        precondition(defaults.integer(forKey: "shortcut") == 4)
        for key in ["columns", "rows", "hotCorner"] { precondition(defaults.object(forKey: key) == nil) }

        defaults.setPersistentDomain(["NSWindow Frame SomeWindow": "ignored"], forName: legacy)
        let unrelated = fresh()
        _ = try launch(unrelated, installed)
        precondition(unrelated.registrations == 1)
        let layoutOnly = fresh()
        let user = Startup(defaults: defaults, service: layoutOnly)
        try user.prepare(appURL: installed, layout: .lunchPad, legacyDomain: legacy)
        precondition(!user.pinchEnabled && layoutOnly.registrations == 0)
        print("Fresh installs, login registration, opt-outs, and 1.x/2.x preference upgrades passed.")
    }
}
