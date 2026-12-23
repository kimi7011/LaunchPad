import Foundation

struct AppRecord {
    let id: String
    let name: String
    let url: URL
    let keywords: String
}

enum AppCatalog {
    static func scan() -> [AppRecord] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/Applications"),
            home.appendingPathComponent("Applications")
        ]
        // Safari can be a hidden symlink into a system cryptex. Keep its public launch URL.
        let extras = [
            "/Applications/Safari.app",
            "/System/Cryptexes/App/System/Applications/Safari.app",
            "/System/Library/CoreServices/Applications/Keychain Access.app"
        ].map { URL(fileURLWithPath: $0) }
        return scan(roots: roots, extras: extras)
    }

    static func scan(roots: [URL], extras: [URL] = []) -> [AppRecord] {
        let manager = FileManager.default
        let preferred = Locale.preferredLanguages
        var seen = Set<String>()
        var apps = [AppRecord]()
        func append(_ url: URL) {
            guard let record = record(at: url, preferred: preferred),
                  seen.insert(record.id.lowercased()).inserted else { return }
            apps.append(record)
        }

        for root in roots {
            guard let files = manager.enumerator(at: root, includingPropertiesForKeys: nil,
                                                options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { continue }
            for case let url as URL in files {
                if url.pathExtension.lowercased() == "app" {
                    files.skipDescendants()
                    autoreleasepool { append(url) }
                } else if files.level >= 4 {
                    // Skip buried sample scripts, plug-ins and support trees.
                    files.skipDescendants()
                }
            }
        }
        for url in extras where manager.fileExists(atPath: url.path) { append(url) }

        // Some releases ship two Siri launchers under different bundle identifiers.
        if seen.contains("com.apple.siri.launcher") {
            apps.removeAll { $0.id == "com.apple.campo" }
        }
        return apps.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private static func record(at url: URL, preferred: [String]) -> AppRecord? {
        guard let bundle = Bundle(url: url), let info = bundle.infoDictionary,
              let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        // Passwords is a launchable system app with an XPC! bundle type.
        if let type = info["CFBundlePackageType"] as? String, type != "APPL",
           (try? url.resourceValues(forKeys: [.isApplicationKey]).isApplication) != true { return nil }
        let id = bundle.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
            ?? "path:" + url.resolvingSymlinksInPath().path
        guard id != Bundle.main.bundleIdentifier, id != "com.apple.apps.launcher",
              id != "com.apple.launchpad.launcher", !id.hasPrefix("folder:") else { return nil }

        // A menu-bar app may legitimately be an LSUIElement. Avoid dropping these.
        let filename = url.deletingPathExtension().lastPathComponent
        let lower = filename.lowercased()
        if lower.hasSuffix(" helper") || lower.contains(" helper (") { return nil }
        if (info["LSBackgroundOnly"] as? NSNumber)?.boolValue == true,
           (info["LSUIElement"] as? NSNumber)?.boolValue != true,
           (info["LSUIElement"] as? NSString)?.boolValue != true { return nil }

        let localized = names(in: bundle, languages: preferred)
        var name = localized.first ?? FileManager.default.displayName(atPath: url.path)
        if name.lowercased().hasSuffix(".app") { name.removeLast(4) }
        if name.isEmpty { name = filename }

        // Bundle identifiers would make "app" match every com.apple.* app.
        var terms = [name, filename]
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let term = info[key] as? String { terms.append(term) }
        }
        terms += localized
        for language in ["en", "zh-Hant", "zh-Hans"] {
            terms += names(in: bundle, languages: [language])
        }
        let keywords = terms.joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        return AppRecord(id: id, name: name, url: url, keywords: keywords)
    }

    // Ask for the target app's localization, independent of the launcher's own resources.
    private static func names(in bundle: Bundle, languages: [String]) -> [String] {
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        let missing = "__LunchPadMissing__"
        let names: [String]
        if #available(macOS 15.4, *) {
            let locales = languages.map { Locale.Language(identifier: $0) }
            names = keys.map {
                bundle.localizedString(forKey: $0, value: missing, table: "InfoPlist", localizations: locales)
            }
        } else {
            guard let language = Bundle.preferredLocalizations(from: bundle.localizations,
                                                               forPreferences: languages).first,
                  let resource = bundle.url(forResource: language, withExtension: "lproj"),
                  let localized = Bundle(url: resource) else { return [] }
            names = keys.map { localized.localizedString(forKey: $0, value: missing, table: "InfoPlist") }
        }
        return names.filter { !$0.isEmpty && $0 != missing }
    }
}
