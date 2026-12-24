// swiftc Sources/Catalog.swift Sources/Layout.swift Tests/ModelTests.swift -o build/model-tests
import Foundation

@main
enum ModelTests {
    private static let manager = FileManager.default

    static func main() throws {
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        try catalog(in: directory)
        try editing(file: directory.appendingPathComponent("layout.json"))
        defaults(file: directory.appendingPathComponent("defaults.json"))
        try recovery(file: directory.appendingPathComponent("recovery.json"))
        if CommandLine.arguments.contains("--installed") {
            installed(file: directory.appendingPathComponent("installed.json"))
        }
        print("Model tests passed.")
    }

    private static func app(_ id: String) -> AppRecord {
        AppRecord(id: id, name: id, url: URL(fileURLWithPath: "/Applications/\(id).app"), keywords: id)
    }

    private static func catalog(in directory: URL) throws {
        let root = directory.appendingPathComponent("Applications")
        func makeApp(_ name: String, id: String) throws {
            let contents = root.appendingPathComponent("\(name).app/Contents")
            let bin = contents.appendingPathComponent("MacOS")
            try manager.createDirectory(at: bin, withIntermediateDirectories: true)
            let plist = ["CFBundleExecutable": "Example", "CFBundlePackageType": "APPL",
                         "CFBundleName": "Example", "CFBundleIdentifier": id]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            let exe = bin.appendingPathComponent("Example")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        }
        try makeApp("Tools/Example", id: "org.example.app")
        try makeApp("Tools/Example.app/Contents/Nested", id: "org.example.nested")
        try makeApp(".Hidden", id: "org.example.hidden")
        try makeApp("Tools/Example Helper", id: "org.example.helper")
        try makeApp("Apps", id: "com.apple.apps.launcher")
        try makeApp("Another", id: "org.example.other")
        let catalog = AppCatalog.scan(roots: [root, root])
        precondition(catalog.map(\.id) == ["org.example.other", "org.example.app"])
        precondition(catalog[1].keywords.contains("example"))
        try makeApp("Second copy", id: "org.example.app")
        let distinct = AppCatalog.scan(roots: [root, root])
        precondition(distinct.count == 3 && Set(distinct.map(\.id)).count == 3)
        precondition(distinct.filter { $0.bundleID == "org.example.app" }.count == 2)
    }

    private static func editing(file: URL) throws {
        let store = LayoutStore(fileURL: file)
        let apps = ["a", "b", "c", "d", "e"].map(app)
        store.reconcile(apps)
        store.move("b", to: 3)
        precondition(store.tiles.map(\.id) == ["a", "c", "d", "b", "e"])
        store.combine("a", into: "d", title: "Test")
        let folder = store.tiles[1].id
        precondition(store.tiles[1].isFolder && store.tiles[1].appIDs == ["d", "a"])
        store.combine("e", into: folder, title: "Ignored")
        store.rename(folder, to: "  工具  ")
        store.rename(folder, to: "  ")
        precondition(store.tiles[1].title == "工具")
        store.moveInFolder(folder, appID: "d", to: 2)
        precondition(store.tiles[1].appIDs == ["a", "e", "d"])
        store.move(folder, to: -1)
        precondition(store.tiles.map(\.id) == [folder, "c", "b"])

        let saved = store.tiles
        let serialized = try Data(contentsOf: file)
        store.reconcile([])
        store.reconcile([app("a"), app("a")])
        store.reset([app("")])
        store.combine(folder, into: "b", title: "Invalid")
        store.combine("c", into: "c", title: "Invalid")
        store.extract("b", from: folder, to: 0)
        store.rename("b", to: "Invalid")
        precondition(store.tiles == saved)
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == serialized)

        // A partial scan hides missing apps. Editing visible items preserves absent ones.
        let restored = LayoutStore(fileURL: file)
        restored.reconcile(apps.reversed())
        precondition(restored.tiles == saved)
        restored.reconcile([app("a"), app("b"), app("d")])
        precondition(restored.tiles.map(\.id) == [folder, "b"])
        precondition(restored.tiles[0].appIDs == ["a", "d"])
        restored.move("b", to: 0)
        restored.moveInFolder(folder, appID: "d", to: 0)
        precondition(restored.tiles[1].appIDs == ["d", "a"])
        restored.reconcile(apps + [app("f")])
        precondition(restored.tiles.map(\.id) == ["b", folder, "c", "f"])
        precondition(restored.tiles[1].appIDs == ["d", "a", "e"])
        restored.extract("a", from: folder, to: Int.max)
        precondition(restored.tiles.last == .app("a"))
        restored.extract("e", from: folder, to: 0)
        precondition(restored.tiles.map(\.id) == ["e", "b", "d", "c", "f", "a"])
        precondition(restored.tiles.allSatisfy { !$0.isFolder && $0.appIDs == [$0.id] })
        restored.reset(apps)
        precondition(restored.tiles == apps.map { .app($0.id) })
    }

    private static func defaults(file: URL) {
        let apps = ["test", "com.apple.Safari", "com.apple.mail", "com.apple.AppStore",
                    "com.apple.Automator", "com.apple.keychainaccess"].map(app)
        let store = LayoutStore(fileURL: file)
        store.reconcile(apps)
        precondition(store.tiles.prefix(3).map(\.id) == ["com.apple.AppStore", "com.apple.Safari", "com.apple.mail"])
        precondition(store.tiles[3].isFolder && store.tiles[3].appIDs == apps.suffix(2).map(\.id))
        precondition(store.tiles.last == .app("test"))
        let id = store.tiles[3].id
        store.reconcile(apps)
        precondition(store.tiles[3].id == id)
    }

    private static func recovery(file: URL) throws {
        let corrupt = try JSONEncoder().encode([Tile.app("a"), Tile.app("a")])
        try corrupt.write(to: file)
        let store = LayoutStore(fileURL: file)
        store.reconcile([app("a")])
        precondition(store.tiles == [.app("a")])
        let backups = try manager.contentsOfDirectory(at: file.deletingLastPathComponent(),
                                                      includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "bak" }
        precondition(backups.count == 1)
        let backup = try Data(contentsOf: backups[0])
        precondition(backup == corrupt)
    }

    private static func installed(file: URL) {
        let apps = AppCatalog.scan()
        precondition(Set(apps.map(\.id)).count == apps.count)
        precondition(!apps.contains { $0.id == "com.apple.apps.launcher" })
        precondition(apps.contains { $0.id == "com.apple.Safari" })
        let calculator = apps.first { $0.id == "com.apple.calculator" }
        for term in ["calculator", "計算機", "计算器"] {
            precondition(calculator?.keywords.contains(term) == true)
        }
        let store = LayoutStore(fileURL: file)
        store.reconcile(apps)
        precondition(Set(store.tiles.flatMap(\.appIDs)) == Set(apps.map(\.id)))
        print("Verified \(apps.count) installed apps and \(store.tiles.count) top-level tiles.")
    }
}
