import Foundation
import CoreServices

struct AppRecord {
    let id: String
    let name: String
    let url: URL
    let keywords: String
    var added: Date = .distantPast
    var lastUsed: Date = .distantPast
    var uses = 0

    var bundleID: String { String(id.prefix { $0 != "|" }) }

    func score(_ words: [String], alias: String?) -> Int? {
        let current = SearchText.fold(alias ?? name)
        let filename = SearchText.fold(url.deletingPathExtension().lastPathComponent)
        let terms = alias.map { keywords + " " + SearchText.terms([$0]) } ?? keywords
        var total = 0
        for word in words {
            if current == word { continue }
            if filename == word { total += 1 }
            else if current.hasPrefix(word) { total += 2 }
            else if filename.hasPrefix(word) { total += 3 }
            else if current.contains(word) { total += 4 }
            else if terms.contains(" " + word) { total += 5 }
            else if terms.contains(word) { total += 6 }
            else { return nil }
        }
        return total
    }
}

enum SearchText {
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    static func terms(_ names: [String]) -> String {
        var result = Set<String>()
        for name in Set(names) {
            var tokens = [String](), word = ""
            for c in name {
                if !c.isLetter && !c.isNumber {
                    if !word.isEmpty { tokens.append(word); word = "" }
                } else {
                    if c.isUppercase && word.last?.isLowercase == true { tokens.append(word); word = "" }
                    word.append(c)
                }
            }
            if !word.isEmpty { tokens.append(word) }
            result.insert(name)
            result.insert(tokens.joined())
            result.insert(String(tokens.compactMap(\.first)))
            result.insert(String(name.filter(\.isUppercase)))
            if name.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }),
               let pinyin = name.applyingTransform(.mandarinToLatin, reverse: false) {
                let parts = fold(pinyin).split { !$0.isLetter && !$0.isNumber }
                result.insert(parts.joined())
                result.insert(String(parts.compactMap(\.first)))
            }
        }
        return " " + fold(result.filter { !$0.isEmpty }.sorted().joined(separator: " "))
    }
}

enum AppCatalog {
    static func scan(extraFolders: [String] = []) -> [AppRecord] {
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
        return scan(roots: roots + extraFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }, extras: extras)
    }

    static func scan(roots: [URL], extras: [URL] = []) -> [AppRecord] {
        let manager = FileManager.default
        let preferred = Locale.preferredLanguages
        var seen = Set<String>(), paths = Set<String>()
        var apps = [AppRecord]()
        func append(_ url: URL) {
            let path = url.resolvingSymlinksInPath().path
            guard paths.insert(path).inserted, !path.lowercased().contains(".app/"),
                  var record = record(at: url, preferred: preferred) else { return }
            if !seen.insert(record.id.lowercased()).inserted {
                let key = record.id + "|" + path
                guard seen.insert(key.lowercased()).inserted else { return }
                record = AppRecord(id: key, name: record.name, url: url, keywords: record.keywords)
            }
            if let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey]) {
                record.added = values.addedToDirectoryDate ?? values.creationDate ?? .distantPast
            }
            if let item = MDItemCreateWithURL(nil, url as CFURL) {
                record.lastUsed = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date ?? .distantPast
                record.uses = (MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? NSNumber)?.intValue ?? 0
            }
            apps.append(record)
        }

        for root in roots {
            guard let files = manager.enumerator(at: root, includingPropertiesForKeys: [.isAliasFileKey],
                                                options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { continue }
            for case let url as URL in files {
                if (try? url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true,
                   let target = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]),
                   target.pathExtension.lowercased() == "app" {
                    files.skipDescendants()
                    append(target)
                } else if url.pathExtension.lowercased() == "app" {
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
              id != "com.apple.launchpad.launcher", !id.hasPrefix("folder:"), !id.hasPrefix("gap:"), !id.contains("|") else { return nil }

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
        let keywords = SearchText.terms(terms)
        return AppRecord(id: id, name: name, url: url, keywords: keywords)
    }

    // Ask for the target app's localization, independent of the launcher's own resources.
    private static func names(in bundle: Bundle, languages: [String]) -> [String] {
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        let missing = "__LaunchPadMissing__"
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
