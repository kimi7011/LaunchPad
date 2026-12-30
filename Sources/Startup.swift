import Foundation
import ServiceManagement

@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// Per-user first run. macOS remains the source of truth for the login item.
@MainActor
struct Startup {
    let defaults: UserDefaults
    let service: LoginItemService
    private let pendingKey = "initialLoginRegistrationPending"

    var pinchEnabled: Bool {
        get { defaults.object(forKey: "pinchEnabled") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "pinchEnabled") }
    }

    static func isInstalled(_ bundle: URL) -> Bool {
        let app = bundle.standardizedFileURL.resolvingSymlinksInPath()
        let roots = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        return app.isFileURL && app.pathExtension == "app" && roots.contains { root in
            app.path.hasPrefix(root.resolvingSymlinksInPath().path + "/")
        }
    }

    private func preparePreferences(layout: LayoutStore.Origin, legacyDomain: String) {
        let ranges = ["columns": 5...9, "rows": 4...7, "hotCorner": 0...4, "shortcut": 0...5]
        let switches = ["hideDockIcon", "hideMenuBarIcon", "disableUpdateChecks"]
        let sharedKeys = Set(ranges.keys).union(switches).union(["lastChecked", "skippedVersion"])
        let currentKeys = sharedKeys.union(["closed", "pinchEnabled", "fingers", "rocket"])
        if layout == .launchPad || currentKeys.contains(where: { defaults.object(forKey: $0) != nil }) {
            // 2.0.0 didn't store a preference when login or pinch was off.
            if defaults.object(forKey: "pinchEnabled") == nil { pinchEnabled = false }
            defaults.set(false, forKey: pendingKey)
            return
        }

        // Only import known 1.x settings. Ignore system defaults, update state
        // and the old app's login registration.
        let old = defaults.persistentDomain(forName: legacyDomain) ?? [:]
        guard layout == .lunchPad || !sharedKeys.union(["fourFingerPinch"]).isDisjoint(with: old.keys) else {
            defaults.set(true, forKey: pendingKey) // New install.
            return
        }
        for (key, range) in ranges {
            guard let value = old[key] as? Int, range.contains(value) else { continue }
            // 2.x inserted Custom before Off.
            defaults.set(key == "shortcut" && value == 5 ? 6 : value, forKey: key)
        }
        for key in switches {
            if let value = old[key] as? Bool { defaults.set(value, forKey: key) }
        }
        pinchEnabled = old["fourFingerPinch"] as? Bool ?? false
        if pinchEnabled { defaults.set(3, forKey: "fingers") } // Four fingers only.
        defaults.set(false, forKey: pendingKey)
    }

    func prepare(appURL: URL, layout: LayoutStore.Origin,
                 legacyDomain: String = "io.github.lunchpad.LunchPad") throws {
        if defaults.object(forKey: pendingKey) == nil {
            preparePreferences(layout: layout, legacyDomain: legacyDomain)
        }
        // Retire the Dock override only after checking for an existing 2.0.0 install.
        defaults.removeObject(forKey: "rocket")
        guard defaults.bool(forKey: pendingKey) else { return }
        switch service.status {
        case .enabled, .requiresApproval:
            // Revocation in System Settings must never trigger re-registration.
            defaults.set(false, forKey: pendingKey)
        case .notRegistered:
            // A preview on the DMG must not become the permanent login item.
            guard Self.isInstalled(appURL) else { return }
            try service.register()
            defaults.set(false, forKey: pendingKey)
        case .notFound: return
        @unknown default: return
        }
    }

    func setLoginEnabled(_ enabled: Bool) throws {
        defaults.set(false, forKey: pendingKey)
        if enabled {
            if service.status != .enabled && service.status != .requiresApproval { try service.register() }
        } else if service.status != .notRegistered {
            try service.unregister()
        }
    }
}
