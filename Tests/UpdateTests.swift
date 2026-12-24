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
        print("Update tests passed.")
    }
}
