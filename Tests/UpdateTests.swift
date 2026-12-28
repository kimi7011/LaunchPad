import Foundation

@main
struct UpdateTests {
    static func main() throws {
        let hash = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let rows: [[String: Any]] = ["v1.9.0", "v1.10.0", "v3.0.0", "v4.0.0", "invalid"].map { tag in
            ["tag_name": tag, "draft": tag == "v3.0.0", "prerelease": tag == "v4.0.0",
             "assets": [["name": "LaunchPad-1.10.0.dmg", "digest": hash, "size": 3]]]
        }
        let releases = try Release.stable(JSONSerialization.data(withJSONObject: rows))
        precondition(releases.map(\.version) == ["1.10.0", "1.9.0"])
        let latest = releases[0]
        precondition(latest.newer(than: "1.9.0") && !latest.newer(than: "1.10.0"))
        precondition(latest.verifies(Data("abc".utf8)))
        precondition(!latest.verifies(Data("abd".utf8)))
        precondition(!latest.verifies(Data("ab".utf8)))
        precondition(releases[1].asset == nil)

        func release(_ assets: [Release.Asset]) -> Release {
            Release(tag_name: "v2.0.2", draft: false, prerelease: false, body: nil, assets: assets)
        }
        let old = Release.Asset(name: "LunchPad-2.0.2.dmg", digest: hash, size: 3)
        let new = Release.Asset(name: "LaunchPad-2.0.2.dmg", digest: hash, size: 3)
        let legacy = release([old])
        precondition(legacy.filename == old.name && legacy.url.lastPathComponent == old.name)
        precondition(legacy.verifies(Data("abc".utf8)) && !legacy.verifies(Data("abd".utf8)))
        precondition(release([old, new]).url.lastPathComponent == new.name)
        for invalid in [Release.Asset(name: old.name, digest: nil, size: 3),
                        .init(name: old.name, digest: "sha256:bad", size: 3),
                        .init(name: old.name, digest: hash, size: 100_000_001),
                        .init(name: old.name, digest: hash, size: 0),
                        .init(name: "../" + old.name, digest: hash, size: 3),
                        .init(name: "LunchPad-2.0.1.dmg", digest: hash, size: 3)] {
            precondition(release([invalid]).asset == nil)
        }
        let bad = Release.Asset(name: new.name, digest: nil, size: 3)
        precondition(release([bad, old]).asset == nil)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkg = dir.appendingPathComponent("Install LaunchPad.pkg")
        let previous = dir.appendingPathComponent("Install LunchPad.pkg")
        precondition(Updates.installer(in: dir) == nil)
        try Data().write(to: previous)
        precondition(Updates.installer(in: dir) == previous)
        try Data().write(to: pkg)
        precondition(Updates.installer(in: dir) == pkg)
        print("Release selection, digest checks and installer compatibility passed.")
    }
}
