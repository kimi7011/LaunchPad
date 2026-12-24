import Foundation
import SQLite3

@main
enum LibraryTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let apps = ["a", "b", "c", "d", "e", "f"].map { name in
            AppRecord(id: name, name: name, url: URL(fileURLWithPath: "/Applications/" + name + ".app"), keywords: name)
        }
        let legacy = directory.appendingPathComponent("layout-v1.json")
        let file = directory.appendingPathComponent("layout-v2.json")
        try JSONEncoder().encode(apps.map { Tile.app($0.id) }).write(to: legacy)
        let store = LayoutStore(fileURL: file)
        store.reconcile(apps.reversed())
        precondition(store.tiles.map(\.id) == apps.map(\.id))
        store.alias("a", name: "  小工具  ")
        precondition(store.name(apps[0]) == "小工具")
        store.setHidden(["b","d"], true)
        precondition(store.tiles.map(\.id) == ["a", "c", "e", "f"])
        let exported = try store.export(columns: 6, rows: 4)
        let snapshot = try LayoutSnapshot.decode(exported)
        precondition(snapshot.aliases["a"] == "小工具" && snapshot.hidden == ["b","d"] && snapshot.columns == 6)
        store.setHidden(["b","d"], false)
        store.move(["b","d"], to: 8, free: true)
        precondition(store.tiles.count == 10 && store.tiles[1].isSpace && store.tiles[3].isSpace)
        precondition(store.tiles.suffix(2).map(\.id) == ["b","d"])
        store.move(["a"], to: 2, free: true)
        precondition(store.tiles[2].id == "a" && store.tiles[3].id == "c")
        store.compact()
        let group = store.group(["a","c"], into: nil, title: "AC")!
        let other = store.group(["b","e"], into: "d", title: "DBE")!
        let merged = store.group([group], into: other, title: "")!
        precondition(merged == other)
        precondition(Set(store.tiles.first { $0.id == other }!.appIDs) == ["a","b","c","d","e"])
        store.extract(["d","b"], from: other, to: 0)
        precondition(store.tiles.first?.id == "d")
        store.dissolve([other])
        store.arrange(store.tiles.reversed())
        precondition(store.tiles.count == 6 && !store.tiles.contains(where: \.isFolder))
        try store.restore(snapshot, apps: apps, columns: 8, rows: 6)
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("before-import-") }
        let previous = try LayoutSnapshot.decode(Data(contentsOf: backups[0]))
        precondition(previous.columns == 8 && previous.rows == 6 && previous.hidden.isEmpty)
        let reopened = LayoutStore(fileURL: file)
        reopened.reconcile(apps)
        precondition(reopened.tiles == store.tiles && reopened.aliases == store.aliases && reopened.hidden == store.hidden)
        for bad in [LayoutSnapshot(tiles: [.app("a"),.app("a")]), LayoutSnapshot(tiles: [.app("missing")])] {
            do { try store.restore(bad, apps: apps); fatalError("Corrupt data imported") }
            catch { precondition(store.snapshot == snapshot) }
        }
        let search = SearchText.terms(["計算機", "Visual Studio Code", "QuickTime Player"])
        for word in ["jisuanji", "jsj", "vsc", "qtp", "quicktimeplayer"] { precondition(search.contains(word), word) }
        precondition(apps[0].score(["xgj"], alias: "小工具") != nil)
        try databases(directory, apps)
        print("Library, pinyin, backup and SQLite import tests passed.")
    }

    static func databases(_ directory: URL, _ apps: [AppRecord]) throws {
        func create(_ name: String, _ sql: String) -> URL {
            let url = directory.appendingPathComponent(name)
            var connection: OpaquePointer?
            precondition(sqlite3_open(url.path, &connection) == SQLITE_OK)
            defer { sqlite3_close(connection) }
            precondition(sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK)
            return url
        }
        let apple = create("db", """
            CREATE TABLE items (parent_id, type, uuid, ordering);
            CREATE TABLE groups (item_id, title);
            CREATE TABLE apps (item_id, bundleid);
            INSERT INTO items VALUES (0,1,'ROOTPAGE',0),(1,3,'page',0),(2,4,'app',0),(2,2,'folder',1),
              (4,3,'contents',0),(5,4,'b',0),(5,4,'c',1),(1,3,'next',1),(8,4,'d',0);
            INSERT INTO apps VALUES (3,'a'),(6,'b'),(7,'c'),(9,'d');
            INSERT INTO groups VALUES (4,'Tools');
            """)
        let thirdParty = create("Data.store", """
            CREATE TABLE ZPAGEENTRYDATA (ZPAGEINDEX,ZPOSITION,ZKIND,ZAPPPATH,ZFOLDERNAME,ZAPPPATHS);
            INSERT INTO ZPAGEENTRYDATA VALUES (0,0,'app','/Applications/a.app',NULL,NULL),
            (0,1,'folder',NULL,'Tools','["/Applications/b.app","/Applications/c.app"]'),
            (1,0,'app','/Applications/d.app',NULL,NULL);
            """)
        for file in [apple, thirdParty] {
            let original = try Data(contentsOf: file)
            var reader = LayoutReader(apps: apps, capacity: 35)
            let document = try reader.read(file)
            precondition(document.tiles.count == 36 && document.tiles[0].id == "a" && document.tiles[35].id == "d")
            precondition(document.tiles[1].title == "Tools" && document.tiles[1].appIDs == ["b","c"])
            precondition(document.tiles[2...34].allSatisfy(\.isSpace))
            let after = try Data(contentsOf: file)
            precondition(after == original)
        }
    }
}
