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

    func prepare(appURL: URL, hasExistingLayout: Bool) throws {
        if defaults.object(forKey: pendingKey) == nil {
            // 2.0.0 did not store a preference when login was off. Preserve
            // that state and the older gesture default when upgrading.
            let upgrade = hasExistingLayout || ["lastChecked", "closed", "disableUpdateChecks", "pinchEnabled"]
                .contains { defaults.object(forKey: $0) != nil }
            if upgrade && defaults.object(forKey: "pinchEnabled") == nil { pinchEnabled = false }
            defaults.set(!upgrade, forKey: pendingKey)
        }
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
