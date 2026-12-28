import Foundation
import SQLite3

/// Import only positions and names. Never execute paths from a layout or alter its database.
struct LayoutReader {
    static var nativeURL: URL? {
        let count = confstr(_CS_DARWIN_USER_DIR, nil, 0)
        guard count > 1 else { return nil }
        var path = [CChar](repeating: 0, count: count)
        guard confstr(_CS_DARWIN_USER_DIR, &path, count) == count else { return nil }
        return URL(fileURLWithPath: String(cString: path)).appendingPathComponent("com.apple.dock.launchpad/db/db")
    }

    private let capacity: Int
    private let byID: [String: String]
    private let paths: [String: String]
    private var used = Set<String>()
    private var tiles: [Tile] = []
    private var page: Int?

    init(apps: [AppRecord], capacity: Int) {
        self.capacity = max(1, capacity)
        byID = Dictionary(apps.map { ($0.id.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        paths = Dictionary(apps.map { ($0.url.path, $0.id) }, uniquingKeysWith: { a, _ in a })
    }

    mutating func read(_ url: URL) throws -> LayoutSnapshot {
        used = []
        tiles = []
        page = nil
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        if try stream.read(upToCount: 16) != Data("SQLite format 3\0".utf8) {
            guard (values.fileSize ?? 0) <= LayoutSnapshot.maxBytes else { throw CocoaError(.fileReadTooLarge) }
            return try LayoutSnapshot.decode(Data(contentsOf: url))
        }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadNoPermission)
        }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 4_194_304)
        sqlite3_busy_timeout(db, 750)
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; BEGIN;", nil, nil, nil)
        var probe: OpaquePointer?
        let launchNext = sqlite3_prepare_v2(db, "SELECT ZPAGEINDEX FROM ZPAGEENTRYDATA LIMIT 0", -1, &probe, nil) == SQLITE_OK
        sqlite3_finalize(probe)
        if launchNext { try readEntries(db) } else { try readNative(db) }
        while tiles.last?.isSpace == true { tiles.removeLast() }
        let layout = LayoutSnapshot(tiles: tiles)
        guard !used.isEmpty, layout.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return layout
    }

    private mutating func map(_ reference: String) -> String? {
        guard let id = paths[reference] ?? byID[reference.lowercased()], used.insert(id).inserted else { return nil }
        return id
    }

    private mutating func append(_ ids: [String], title: String?, to number: Int) throws {
        if page != number {
            while !tiles.count.isMultiple(of: capacity) { tiles.append(.space()) }
            page = number
        }
        guard tiles.count < 30000 else { throw CocoaError(.fileReadTooLarge) }
        switch ids.count {
        case 0: tiles.append(.space())
        case 1: tiles.append(.app(ids[0]))
        default:
            let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            tiles.append(.folder(name.isEmpty ? "Apps" : String(name.prefix(80)), containing: ids))
        }
    }

    private func rows(_ db: OpaquePointer?, _ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for _ in 0..<50000 {
            switch sqlite3_step(query) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try body(query)
            default: throw CocoaError(.fileReadCorruptFile)
            }
        }
        throw CocoaError(.fileReadTooLarge)
    }

    private func string(_ query: OpaquePointer, _ n: Int32) -> String {
        guard let text = sqlite3_column_text(query, n), sqlite3_column_bytes(query, n) < 8192 else { return "" }
        return String(cString: text)
    }

    private mutating func readNative(_ db: OpaquePointer?) throws {
        struct Node {
            let id, kind: Int
            let name, bundle: String
        }
        var children = [Int: [Node]](), root: Int?
        try rows(db, """
          SELECT i.rowid, i.parent_id, i.type, i.uuid, g.title, a.bundleid
          FROM items i LEFT JOIN groups g ON i.rowid=g.item_id
          LEFT JOIN apps a ON i.rowid=a.item_id
          ORDER BY i.parent_id, i.ordering, i.rowid
          """) { row in
            let id = Int(sqlite3_column_int64(row, 0))
            let parent = Int(sqlite3_column_int64(row, 1))
            let kind = Int(sqlite3_column_int(row, 2))
            if kind == 1, string(row, 3) == "ROOTPAGE" { root = id }
            children[parent, default: []].append(Node(id: id, kind: kind, name: string(row, 4), bundle: string(row, 5)))
        }
        guard let root, let pages = children[root] else { throw CocoaError(.fileReadCorruptFile) }
        for group in pages where group.kind == 3 {
            for item in children[group.id] ?? [] {
                if item.kind == 2 {
                    let contents = (children[item.id] ?? []).flatMap { node in
                        node.kind == 3 ? (children[node.id] ?? []) : [node]
                    }
                    let members = contents.compactMap { map($0.bundle) }
                    try append(members, title: item.name, to: group.id)
                } else if item.kind == 4 || item.kind == 5 {
                    try append([item.bundle].compactMap { map($0) }, title: nil, to: group.id)
                }
            }
        }
    }

    // LaunchNext SwiftData page entries. Only match known paths and simple serialized arrays.
    private mutating func readEntries(_ db: OpaquePointer?) throws {
        var entries = [(Int, String, [String])]()
        try rows(db, """
           SELECT ZPAGEINDEX, ZKIND, ZAPPPATH, ZFOLDERNAME, ZAPPPATHS
           FROM ZPAGEENTRYDATA ORDER BY ZPAGEINDEX, ZPOSITION
           """) { row in
            let number = Int(sqlite3_column_int(row, 0))
            let kind = string(row, 1)
            var members = [String]()
            if kind == "folder", let bytes = sqlite3_column_blob(row, 4) {
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 4)))
                members = (try? PropertyListDecoder().decode([String].self, from: data)) ??
                    (try? JSONDecoder().decode([String].self, from: data)) ?? []
            } else if kind == "app" || kind == "missing" { members = [string(row, 2)] }
            entries.append((number, string(row, 3), members))
        }
        for (number, name, members) in entries {
            let ids = members.compactMap { map($0) }
            try append(ids, title: name, to: number)
        }
    }
}
