import AppKit
import CryptoKit

struct Release: Decodable {
    struct Asset: Decodable {
        let name: String
        let digest: String?
        let size: Int
    }
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let body: String?
    let assets: [Asset]
    static let project = "https://github.com/kimi7011/LaunchPad"
    static let feed = URL(string: "https://api.github.com/repos/kimi7011/LaunchPad/releases?per_page=30")!
    var version: String { String(tag_name.dropFirst()) }
    private var currentName: String { "LaunchPad-\(version).dmg" }
    var filename: String { asset?.name ?? currentName }
    var url: URL { URL(string: "\(Self.project)/releases/download/\(tag_name)/\(filename)")! }
    var asset: Asset? {
        // Prefer the current name regardless of upload order. Only consider
        // the old name if the current file is absent, never after a failed check.
        let current = assets.first { $0.name == currentName }
        guard let file = current ?? assets.first(where: { $0.name == "LunchPad-\(version).dmg" }),
              (1...100_000_000).contains(file.size), let digest = file.digest,
              digest.wholeMatch(of: try! Regex(#"sha256:[0-9a-f]{64}"#)) != nil else { return nil }
        return file
    }
    static func stable(_ data: Data) throws -> [Release] {
        try JSONDecoder().decode([Release].self, from: data).filter {
            !$0.draft && !$0.prerelease &&
            $0.tag_name.wholeMatch(of: try! Regex(#"v[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}"#)) != nil
        }.sorted { $0.newer(than: $1.version) }
    }
    func newer(than current: String) -> Bool {
        version.compare(current, options: .numeric) == .orderedDescending
    }
    func verifies(_ data: Data) -> Bool {
        guard let asset, data.count == asset.size else { return false }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return asset.digest == "sha256:" + hash
    }
}

@MainActor
final class Updates: NSObject {
    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var busy = false
    private var manual = false
    var beforePrompt: (() -> Void)?
    private var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0" }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check(false) }
        }
        Task { try? await Task.sleep(for: .seconds(5)); check(false) }
    }

    @objc func checkNow() { check(true) }

    private func check(_ requested: Bool) {
        if downloading { return }
        if busy { if requested { manual = true }; return }
        if !requested {
            if defaults.bool(forKey: "disableUpdateChecks") { return }
            if let last = defaults.object(forKey: "lastChecked") as? Date, Date().timeIntervalSince(last) < 3590 { return }
        }
        defaults.set(Date(), forKey: "lastChecked")
        busy = true
        manual = requested
        Task {
            defer { busy = false }
            do {
                let request = URLRequest(url: Release.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let list = try Release.stable(data)
                guard let latest = list.first, latest.newer(than: current) else {
                    if manual { message(tr("目前已是最新版本", "You’re up to date"), "LaunchPad " + current) }
                    return
                }
                guard manual || defaults.string(forKey: "skippedVersion") != latest.version else { return }
                guard NSApp.modalWindow == nil, !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
                prompt(latest, list)
            } catch {
                if manual { message(tr("無法檢查更新", "Update check failed"), error.localizedDescription) }
            }
        }
    }

    private func message(_ title: String, _ detail: String) {
        beforePrompt?()
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    private func prompt(_ release: Release, _ list: [Release]) {
        beforePrompt?()
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = tr("有新版 LaunchPad 可用", "LaunchPad update available")
        alert.informativeText = "\(current) → \(release.version)\n" + tr(
            "下載並驗證後會開啟安裝程式，請依提示完成安裝。", "After verification, follow the installer prompts to finish updating.")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 355, height: 164))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.font = .systemFont(ofSize: 12)
        text.string = list.prefix(3).map { $0.tag_name + "\n" + String(($0.body ?? "").prefix(2400)) }.joined(separator: "\n\n")
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: tr("立即更新", "Update Now"))
        alert.addButton(withTitle: tr("稍後", "Later")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: tr("略過此版本", "Skip This Version"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: download(release)
        case .alertThirdButtonReturn: defaults.set(release.version, forKey: "skippedVersion")
        default: break
        }
    }

    private var downloading = false
    private func download(_ release: Release) {
        guard !downloading else { return }
        downloading = true
        let progress = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 66), styleMask: [.titled], backing: .buffered, defer: false)
        progress.title = tr("正在下載並驗證 LaunchPad…", "Downloading and verifying LaunchPad…")
        let bar = NSProgressIndicator(frame: NSRect(x: 20, y: 22, width: 280, height: 20))
        bar.isIndeterminate = true
        progress.contentView?.addSubview(bar)
        bar.startAnimation(nil)
        progress.center()
        progress.makeKeyAndOrderFront(nil)
        Task {
            defer { downloading = false; progress.orderOut(nil) }
            do {
                let target = try await Self.prepare(release)
                progress.orderOut(nil)
                if Bundle.main.bundleURL.path == "/Applications/LaunchPad.app" {
                    guard NSWorkspace.shared.open(target) else { throw URLError(.cannotOpenFile) }
                    NSApp.terminate(nil)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([target.deletingLastPathComponent().appendingPathComponent("LaunchPad.app")])
                    message(tr("新版已就緒", "Update ready"), tr("結束 LaunchPad 後，請將新版拖到原安裝位置並重新開啟。", "Quit LaunchPad, replace your existing copy with the new app, then reopen it."))
                }
            } catch {
                progress.orderOut(nil)
                message(tr("更新未完成", "Update failed"), error.localizedDescription)
            }
        }
    }

    nonisolated static func installer(in mount: URL) -> URL? {
        for name in ["Install LaunchPad.pkg", "Install LunchPad.pkg"] {
            let url = mount.appendingPathComponent(name)
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { return url }
        }
        return nil
    }

    nonisolated static func prepare(_ release: Release) async throws -> URL {
        guard release.asset != nil else { throw URLError(.fileDoesNotExist) }
        let (file, response) = try await URLSession.shared.download(from: release.url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
              release.verifies(try Data(contentsOf: file, options: .mappedIfSafe)) else {
            throw URLError(.cannotDecodeContentData)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let image = dir.appendingPathComponent(release.filename)
        try FileManager.default.moveItem(at: file, to: image)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("LaunchPad-" + UUID().uuidString)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["attach", "-readonly", "-nobrowse", "-mountpoint", mount.path, image.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let pkg = installer(in: mount) else { throw URLError(.cannotOpenFile) }
        return pkg
    }
}
