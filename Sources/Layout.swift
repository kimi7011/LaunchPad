import Foundation

struct Tile: Codable, Equatable {
    let id: String
    var title: String?
    var appIDs: [String]
    var isFolder: Bool { title != nil }

    static func app(_ id: String) -> Tile {
        Tile(id: id, title: nil, appIDs: [id])
    }

    static func folder(_ name: String, containing ids: [String]) -> Tile {
        Tile(id: "folder:" + UUID().uuidString, title: name, appIDs: ids)
    }
}

/// The UI reads tiles on the main thread after reconciling the latest catalog.
/// The saved layout retains apps missing from a partial scan, including folder positions.
final class LayoutStore {
    private(set) var tiles = [Tile]()
    private var saved = [Tile]()
    private var visible = Set<String>()
    private let fileURL: URL
    private var canWrite = true

    convenience init() {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        self.init(fileURL: support.appendingPathComponent("LunchPad/layout-v1.json"))
    }

    init(fileURL: URL) {
        self.fileURL = fileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let layout = try JSONDecoder().decode([Tile].self, from: Data(contentsOf: fileURL))
            guard Self.isValid(layout) else { throw CocoaError(.fileReadCorruptFile) }
            saved = layout
        } catch {
            // Never overwrite an unreadable file without preserving the original.
            let backup = fileURL.appendingPathExtension(UUID().uuidString + ".bak")
            do {
                try FileManager.default.copyItem(at: fileURL, to: backup)
            } catch {
                canWrite = false
            }
            NSLog("LunchPad could not load the layout: %@", error.localizedDescription)
        }
    }

    func reconcile(_ apps: [AppRecord]) {
        guard let ids = Self.validIDs(apps) else { return }
        visible = ids
        if saved.isEmpty {
            saved = Self.defaultLayout(apps)
            commit()
            return
        }
        let known = Set(saved.flatMap(\.appIDs))
        let additions = apps.filter { !known.contains($0.id) }
        if additions.isEmpty {
            refresh()
        } else {
            saved += additions.map { .app($0.id) }
            commit()
        }
    }

    func reset(_ apps: [AppRecord]) {
        guard let ids = Self.validIDs(apps) else { return }
        visible = ids
        saved = Self.defaultLayout(apps)
        commit()
    }

    func move(_ id: String, to index: Int) {
        guard let source = position(id) else { return }
        let tile = saved.remove(at: source)
        saved.insert(tile, at: insertionIndex(index))
        commit()
    }

    func combine(_ source: String, into target: String, title: String) {
        guard source != target, let from = position(source), !saved[from].isFolder,
              let to = position(target) else { return }
        if saved[to].isFolder {
            saved[to].appIDs.append(source)
        } else {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            saved[to] = .folder(name.isEmpty ? Self.other : name, containing: [target, source])
        }
        saved.remove(at: from)
        commit()
    }

    func rename(_ id: String, to title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = position(id), saved[i].isFolder else { return }
        saved[i].title = name
        commit()
    }

    func extract(_ appID: String, from folderID: String, to index: Int) {
        guard visible.contains(appID), let i = position(folderID), saved[i].isFolder,
              let source = saved[i].appIDs.firstIndex(of: appID) else { return }
        saved[i].appIDs.remove(at: source)
        if saved[i].appIDs.count == 1 {
            saved[i] = .app(saved[i].appIDs[0])
        }
        saved.insert(.app(appID), at: insertionIndex(index))
        commit()
    }

    func moveInFolder(_ folderID: String, appID: String, to index: Int) {
        guard visible.contains(appID), let i = position(folderID), saved[i].isFolder,
              let source = saved[i].appIDs.firstIndex(of: appID) else { return }
        var ids = saved[i].appIDs
        ids.remove(at: source)
        let target = ids.indices.filter { visible.contains(ids[$0]) }.dropFirst(max(0, index)).first
        ids.insert(appID, at: target ?? ids.endIndex)
        saved[i].appIDs = ids
        commit()
    }

    private func position(_ id: String) -> Int? {
        guard tiles.contains(where: { $0.id == id }) else { return nil }
        return saved.firstIndex { $0.id == id }
    }

    // The provided index always refers to the visible order *after* removing the source.
    private func insertionIndex(_ index: Int) -> Int {
        let indices = saved.indices.filter { !visible.isDisjoint(with: saved[$0].appIDs) }
        return indices.dropFirst(max(0, index)).first ?? saved.endIndex
    }

    private func refresh() {
        tiles = saved.compactMap { tile in
            var copy = tile
            copy.appIDs = tile.appIDs.filter(visible.contains)
            return copy.appIDs.isEmpty ? nil : copy
        }
    }

    private func commit() {
        assert(Self.isValid(saved))
        refresh()
        guard canWrite else { return }
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("LunchPad could not save the layout: %@", error.localizedDescription)
        }
    }

    private static func isAppID(_ id: String) -> Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !id.hasPrefix("folder:")
    }

    private static func validIDs(_ apps: [AppRecord]) -> Set<String>? {
        guard !apps.isEmpty, apps.allSatisfy({ isAppID($0.id) && $0.url.isFileURL && !$0.name.isEmpty })
        else { return nil }
        let ids = Set(apps.map(\.id))
        return ids.count == apps.count ? ids : nil
    }

    private static func isValid(_ layout: [Tile]) -> Bool {
        var tiles = Set<String>()
        var apps = Set<String>()
        for tile in layout {
            guard tiles.insert(tile.id).inserted,
                  tile.appIDs.allSatisfy({ isAppID($0) && apps.insert($0).inserted }) else { return false }
            if tile.isFolder {
                guard tile.id.hasPrefix("folder:"), tile.appIDs.count >= 2 else { return false }
            } else if tile.appIDs != [tile.id] {
                return false
            }
        }
        return true
    }

    private static var other: String {
        Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "其他" : "Other"
    }

    private static func defaultLayout(_ apps: [AppRecord]) -> [Tile] {
        // Identify built-in apps by bundle identifier so localization and renaming
        // don't shuffle the initial pages. Newly discovered apps are appended later.
        let first = [
            "appstore", "safari", "mail", "addressbook", "ical", "reminders", "notes",
            "facetime", "mobilesms", "maps", "findmy", "photobooth", "photos", "preview",
            "music", "podcasts", "tv", "voicememos", "stocks", "ibooksx", "dictionary",
            "calculator", "home", "siri.launcher", "campo", "news", "clock", "weather", "shortcuts",
            "systempreferences"
        ]
        let next = [
            "screencontinuity", "passwords", "freeform", "quicktimeplayerx", "textedit",
            "stickies", "chess", "helpviewer", "generativeplaygroundapp", "journal", "games", "mobilephone"
        ]
        let extraUtilities: Set<String> = [
            "com.apple.automator", "com.apple.fontbook", "com.apple.image_capture",
            "com.apple.exposelauncher", "com.apple.backup.launcher", "com.apple.keychainaccess"
        ]
        var remaining = apps
        func take(_ keys: [String]) -> [Tile] {
            keys.compactMap { key in
                guard let i = remaining.firstIndex(where: { $0.id.lowercased() == "com.apple." + key })
                else { return nil }
                return Tile.app(remaining.remove(at: i).id)
            }
        }
        var result = take(first)
        let utilities = remaining.filter {
            $0.url.path.hasPrefix("/System/Applications/Utilities/") || extraUtilities.contains($0.id.lowercased())
        }.map(\.id)
        if utilities.count > 1 {
            result.append(.folder(other, containing: utilities))
            let grouped = Set(utilities)
            remaining.removeAll { grouped.contains($0.id) }
        }
        result += take(next)
        result += remaining.map { .app($0.id) }
        return result
    }
}
