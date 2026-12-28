import Foundation

struct Tile: Codable, Equatable {
    let id: String
    var title: String?
    var appIDs: [String]
    var isFolder: Bool { title != nil }

    var isSpace: Bool { appIDs.isEmpty && title == nil }
    static func space() -> Tile { Tile(id: "gap:" + UUID().uuidString, title: nil, appIDs: []) }

    static func app(_ id: String) -> Tile {
        Tile(id: id, title: nil, appIDs: [id])
    }

    static func folder(_ name: String, containing ids: [String]) -> Tile {
        Tile(id: "folder:" + UUID().uuidString, title: name, appIDs: ids)
    }
}

struct LayoutSnapshot: Codable, Equatable {
    static let maxBytes = 16_777_216
    var version = 2
    var tiles: [Tile]
    var hidden = Set<String>()
    var aliases = [String: String]()
    var columns: Int?
    var rows: Int?

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
        let decoder = JSONDecoder()
        let result: Self
        if let legacy = try? decoder.decode([Tile].self, from: data) {
            result = Self(tiles: legacy)
        } else {
            result = try decoder.decode(Self.self, from: data)
        }
        guard result.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    static func validID(_ id: String) -> Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !id.hasPrefix("folder:") && !id.hasPrefix("gap:") && id.utf8.count <= 8192
    }

    var isValid: Bool {
        guard version == 2, tiles.count <= 50000,
              (5...9).contains(columns ?? 7), (4...7).contains(rows ?? 5) else { return false }
        var seen = Set<String>(), apps = Set<String>()
        for tile in tiles {
            guard seen.insert(tile.id).inserted,
                  tile.appIDs.allSatisfy({ Self.validID($0) && apps.insert($0).inserted }) else { return false }
            if tile.isSpace {
                guard tile.id.hasPrefix("gap:") else { return false }
            } else if tile.isFolder {
                guard tile.id.hasPrefix("folder:"), tile.appIDs.count >= 2,
                      let name = tile.title, !name.isEmpty, name.count <= 1024 else { return false }
            } else if tile.appIDs != [tile.id] { return false }
        }
        return hidden.isSubset(of: apps) && aliases.allSatisfy { apps.contains($0.key) && $0.value.count <= 80 }
    }
}

/// Keep temporarily unavailable and hidden apps in the saved order. User edits operate
/// on identifiers, never on a stale index in the saved document.
final class LayoutStore {
    // Startup must distinguish a 1.x upgrade from an existing 2.x profile,
    // even when the file is empty or cannot be decoded.
    enum Origin { case none, lunchPad, launchPad }
    let origin: Origin
    private(set) var tiles = [Tile]()
    private(set) var snapshot = LayoutSnapshot(tiles: [])
    private var installed = Set<String>()
    private var visible: Set<String> { installed.subtracting(snapshot.hidden) }
    private let fileURL: URL
    private var canWrite = true
    var hidden: Set<String> { snapshot.hidden }
    var aliases: [String: String] { snapshot.aliases }
    private var saved: [Tile] {
        get { snapshot.tiles }
        set { snapshot.tiles = newValue }
        _modify { yield &snapshot.tiles }
    }

    convenience init() {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        self.init(fileURL: support.appendingPathComponent("LaunchPad/layout-v2.json"))
    }

    init(fileURL: URL) {
        self.fileURL = fileURL
        let directory = fileURL.deletingLastPathComponent()
        var sources: [(url: URL, origin: Origin)] = [(fileURL, .launchPad)]
        if fileURL.lastPathComponent == "layout-v2.json" {
            sources.append((directory.appendingPathComponent("layout-v1.json"), .launchPad))
            if directory.lastPathComponent == "LaunchPad" {
                let support = directory.deletingLastPathComponent()
                sources.append((support.appendingPathComponent("LunchPad/layout-v1.json"), .lunchPad))
            }
        }
        guard let (source, origin) = sources.first(where: { FileManager.default.fileExists(atPath: $0.url.path) }) else {
            self.origin = .none
            return
        }
        self.origin = origin
        do {
            let info = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true else {
                if source == fileURL { canWrite = false }
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            guard (info.fileSize ?? 0) <= LayoutSnapshot.maxBytes else {
                throw CocoaError(.fileReadTooLarge)
            }
            snapshot = try LayoutSnapshot.decode(Data(contentsOf: source))
            // A scan with no newly installed apps never commits. Materialize v2
            // now so later edits in LunchPad cannot change the migrated layout.
            if source != fileURL { save() }
        } catch {
            // Legacy files are read-only inputs. Only the destination needs
            // a backup before recovery is allowed to overwrite it.
            if source == fileURL && canWrite {
                do {
                    try FileManager.default.copyItem(at: source, to: source.appendingPathExtension(UUID().uuidString + ".bak"))
                } catch { canWrite = false }
            }
            NSLog("LaunchPad could not load the layout: %@", error.localizedDescription)
        }
    }

    private func validIDs(_ apps: [AppRecord]) -> Set<String>? {
        guard !apps.isEmpty, apps.allSatisfy({ LayoutSnapshot.validID($0.id) && $0.url.isFileURL && !$0.name.isEmpty })
        else { return nil }
        let ids = Set(apps.map(\.id))
        return ids.count == apps.count ? ids : nil
    }

    func reconcile(_ apps: [AppRecord]) {
        guard let ids = validIDs(apps) else { return }
        installed = ids
        if saved.isEmpty { saved = Self.defaultLayout(apps); commit(); return }
        let additions = ids.subtracting(saved.flatMap(\.appIDs))
        if additions.isEmpty { refresh() }
        else {
            saved += apps.filter { additions.contains($0.id) }.map { .app($0.id) }
            commit()
        }
    }

    func reset(_ apps: [AppRecord]) {
        guard let ids = validIDs(apps) else { return }
        installed = ids
        saved = Self.defaultLayout(apps) + saved.flatMap(\.appIDs).filter { !ids.contains($0) }.map(Tile.app)
        commit()
    }

    func export(columns: Int, rows: Int) throws -> Data {
        var copy = snapshot
        copy.columns = columns
        copy.rows = rows
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(copy)
    }

    var directory: URL { fileURL.deletingLastPathComponent() }

    func restore(_ document: LayoutSnapshot, apps: [AppRecord], columns: Int = 7, rows: Int = 5) throws {
        guard canWrite, document.isValid, let ids = validIDs(apps) else { throw CocoaError(.fileReadCorruptFile) }
        let known = Set(document.tiles.flatMap(\.appIDs))
        guard !known.isDisjoint(with: ids) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if !saved.isEmpty {
            let backup = parent.appendingPathComponent("before-import-\(UUID().uuidString).json")
            try export(columns: columns, rows: rows).write(to: backup, options: .atomic)
        }
        var next = document
        next.tiles += apps.filter { !known.contains($0.id) }.map { .app($0.id) }
        guard next.isValid else { throw CocoaError(.fileReadCorruptFile) }
        try JSONEncoder().encode(next).write(to: fileURL, options: .atomic)
        installed = ids
        snapshot = next
        refresh()
    }

    func name(_ app: AppRecord) -> String { aliases[app.id] ?? app.name }

    func alias(_ id: String, name: String) {
        guard installed.contains(id) else { return }
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        snapshot.aliases[id] = clean.isEmpty ? nil : clean
        commit()
    }

    func setHidden(_ ids: Set<String>, _ hide: Bool) {
        if hide { snapshot.hidden.formUnion(ids.intersection(installed)) }
        else { snapshot.hidden.subtract(ids) }
        commit()
    }

    func rename(_ id: String, to title: String) {
        let name = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !name.isEmpty, let i = saved.firstIndex(where: { $0.id == id && $0.isFolder }) else { return }
        saved[i].title = name
        commit()
    }

    func dissolve(_ ids: Set<String>) {
        saved = saved.flatMap { $0.isFolder && ids.contains($0.id) ? $0.appIDs.map(Tile.app) : [$0] }
        commit()
    }

    func compact() { saved.removeAll(where: \.isSpace); commit() }

    func move(_ id: String, to index: Int) { move([id], to: index) }

    func move(_ ids: [String], to index: Int, free: Bool = false) {
        let set = Set(ids)
        let moving = saved.filter { set.contains($0.id) && !$0.isSpace }
        guard !moving.isEmpty, moving.count == set.count else { return }
        place(moving, to: index, free: free)
        commit()
    }

    private func place(_ moving: [Tile], to index: Int, free: Bool) {
        let keys = Set(moving.map(\.id))
        if free {
            saved = saved.map { keys.contains($0.id) ? Tile.space() : $0 }
            var cells = positions()
            var cursor = max(0, min(index, cells.count + 128))
            while cells.count < cursor {
                cells.append(saved.count)
                saved.append(.space())
            }
            var copy = saved
            for item in moving {
                if cursor < cells.count && copy[cells[cursor]].isSpace {
                    copy[cells[cursor]] = item
                } else if cursor >= cells.count {
                    copy.append(item)
                } else {
                    // Shift the occupied run to the next vacant slot without moving other pages.
                    var carry = item
                    for n in cursor..<cells.count {
                        swap(&copy[cells[n]], &carry)
                        if carry.isSpace { break }
                    }
                    if !carry.isSpace { cells.append(copy.count); copy.append(carry) }
                }
                cursor += 1
            }
            saved = copy
        } else {
            saved.removeAll { keys.contains($0.id) }
            let dest = positions().dropFirst(max(0, index)).first ?? saved.endIndex
            saved.insert(contentsOf: moving, at: dest)
        }
    }

    func combine(_ source: String, into target: String, title: String) {
        guard visible.contains(source) else { return }
        group([source], into: target, title: title)
    }

    // Move whole tiles or selected children, preserving child order and collapsing singletons.
    private func removing(_ ids: Set<String>, leaveSpaces: Bool) -> [Tile] {
        var picked = [Tile](), rest = [Tile]()
        for var tile in saved {
            if ids.contains(tile.id) && !tile.isSpace {
                picked.append(tile)
                if leaveSpaces { rest.append(.space()) }
            } else if tile.isFolder {
                picked += tile.appIDs.filter(ids.contains).map(Tile.app)
                tile.appIDs.removeAll(where: ids.contains)
                if tile.appIDs.count == 1 { rest.append(.app(tile.appIDs[0])) }
                else if !tile.appIDs.isEmpty { rest.append(tile) }
                else if leaveSpaces { rest.append(.space()) }
            } else { rest.append(tile) }
        }
        saved = rest
        return picked
    }

    @discardableResult
    func group(_ sources: Set<String>, into target: String?, title: String, free: Bool = false) -> String? {
        let original = saved
        let keys = Set(original.filter { !$0.isSpace }.map(\.id)).union(visible)
        guard !sources.isEmpty, sources.isSubset(of: keys) else { return nil }
        if let target {
            guard !sources.contains(target), let destination = original.first(where: { $0.id == target && !$0.isSpace }),
                  sources.isDisjoint(with: destination.appIDs) else { return nil }
        }
        let first = original.firstIndex { sources.contains($0.id) || !sources.isDisjoint(with: $0.appIDs) } ?? 0
        let picked = removing(sources, leaveSpaces: free)
        let items = picked.flatMap(\.appIDs)
        let label = title.isEmpty ? Self.other : title
        let folderID: String
        if let target, let i = saved.firstIndex(where: { $0.id == target }) {
            if saved[i].isFolder { saved[i].appIDs += items }
            else { saved[i] = .folder(label, containing: [target] + items) }
            folderID = saved[i].id
        } else {
            guard items.count > 1, target == nil else { saved = original; return nil }
            let tile = Tile.folder(label, containing: items)
            if free && saved.indices.contains(first) && saved[first].isSpace { saved[first] = tile }
            else { saved.insert(tile, at: min(saved.count, first)) }
            folderID = tile.id
        }
        commit()
        return folderID
    }

    func extract(_ appID: String, from folderID: String, to index: Int) {
        extract([appID], from: folderID, to: index)
    }

    func extract(_ ids: Set<String>, from folderID: String, to index: Int, free: Bool = false) {
        guard let folder = tiles.first(where: { $0.id == folderID && $0.isFolder }),
              !ids.isEmpty, ids.isSubset(of: folder.appIDs) else { return }
        let picked = removing(ids, leaveSpaces: free)
        place(picked, to: index, free: free)
        commit()
    }

    func moveInFolder(_ folderID: String, appID: String, to index: Int) {
        moveInFolder(folderID, ids: [appID], to: index)
    }

    func moveInFolder(_ folderID: String, ids: Set<String>, to index: Int) {
        guard let i = saved.firstIndex(where: { $0.id == folderID && $0.isFolder }),
              ids.isSubset(of: saved[i].appIDs) else { return }
        var members = saved[i].appIDs
        let picked = members.filter(ids.contains)
        members.removeAll(where: ids.contains)
        let shown = visible
        let pos = members.indices.filter { shown.contains(members[$0]) }.dropFirst(max(0, index)).first
        members.insert(contentsOf: picked, at: pos ?? members.endIndex)
        saved[i].appIDs = members
        commit()
    }

    // Apply a one-time ordering to visible cells and leave disconnected entries intact.
    func arrange(_ order: [Tile]) {
        let ordered = order.filter { !$0.isSpace }
        let current = tiles.filter { !$0.isSpace }
        guard ordered.count == current.count, Set(ordered.map(\.id)) == Set(current.map(\.id)) else { return }
        let byID = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
        var next = ordered.makeIterator()
        let shown = visible
        saved = saved.filter { !$0.isSpace }.map { tile in
            guard !shown.isDisjoint(with: tile.appIDs), let id = next.next()?.id else { return tile }
            return byID[id] ?? tile
        }
        commit()
    }

    private func positions() -> [Int] {
        let shown = visible
        return saved.indices.filter { saved[$0].isSpace || !shown.isDisjoint(with: saved[$0].appIDs) }
    }

    private func refresh() {
        let shown = visible
        tiles = saved.compactMap { tile in
            if tile.isSpace { return tile }
            var copy = tile
            copy.appIDs = tile.appIDs.filter(shown.contains)
            return copy.appIDs.isEmpty ? nil : copy
        }
        while tiles.last?.isSpace == true { tiles.removeLast() }
    }

    private func commit() {
        while saved.last?.isSpace == true { saved.removeLast() }
        assert(snapshot.isValid)
        refresh()
        save()
    }

    private func save() {
        guard canWrite else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
        } catch { NSLog("LaunchPad could not save the layout: %@", error.localizedDescription) }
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
