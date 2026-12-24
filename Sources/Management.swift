import AppKit
import UniformTypeIdentifiers

extension Integration {
    @objc func unhide(_ sender: NSButton) {
        guard let launcher else { return }
        let menu = NSMenu()
        func restore(_ ids: Set<String>) {
            launcher.store.setHidden(ids, false)
            launcher.reloadLibrary()
            refreshPanel()
        }
        let ids = launcher.store.hidden
        menu.addItem(CommandItem(tr("全部顯示", "Show All"), "eye") { restore(ids) })
        menu.addItem(.separator())
        for id in ids.sorted() {
            let name = launcher.apps[id].map(launcher.store.name) ?? id
            let item = CommandItem(name, "eye") { restore([id]) }
            item.toolTip = launcher.apps[id]?.url.path ?? id
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc func addFolder() {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.allowsMultipleSelection = true
        dialog.prompt = tr("加入", "Add")
        guard dialog.runModal() == .OK else { return }
        var paths = defaults.stringArray(forKey: "folders") ?? []
        for url in dialog.urls {
            let path = url.resolvingSymlinksInPath().path
            if !paths.contains(path) { paths.append(path) }
        }
        setFolders(paths)
    }

    private func setFolders(_ paths: [String]) {
        defaults.set(paths, forKey: "folders")
        launcher?.onRefresh?()
        refreshPanel()
    }

    @objc func removeFolder(_ sender: NSButton) {
        let menu = NSMenu()
        let paths = defaults.stringArray(forKey: "folders") ?? []
        for path in paths {
            menu.addItem(CommandItem((path as NSString).abbreviatingWithTildeInPath, "minus.circle") { [weak self] in
                self?.setFolders(paths.filter { $0 != path })
            })
        }
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc func rearrange(_ sender: NSButton) {
        guard let launcher else { return }
        let menu = NSMenu()
        func action(_ title: String, _ symbol: String, _ perform: @escaping () -> Void) {
            menu.addItem(CommandItem(title, symbol) { [weak self] in
                guard let self else { return }
                let warning = NSAlert()
                warning.messageText = title
                warning.informativeText = tr("將改寫自訂排列，並先備份目前版面。", "This replaces your custom order after saving a backup.")
                warning.addButton(withTitle: tr("取消", "Cancel"))
                warning.addButton(withTitle: tr("套用", "Apply"))
                guard warning.runModal() == .alertSecondButtonReturn else { return }
                do {
                    let dir = launcher.store.directory
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let url = dir.appendingPathComponent("before-arrange-\(UUID().uuidString).json")
                    try launcher.store.export(columns: self.columns, rows: self.rows).write(to: url, options: .atomic)
                    perform()
                    launcher.changeOrder(.manual)
                    self.refreshPanel()
                } catch { NSAlert(error: error).runModal() }
            })
        }
        for order in AppOrder.allCases where order != .manual {
            action(order.title, "arrow.up.arrow.down") {
                launcher.store.arrange(launcher.sort(launcher.store.tiles, by: order))
            }
        }
        menu.addItem(.separator())
        for first in [true, false] {
            action(first ? tr("檔案夾置前", "Folders First") : tr("檔案夾置後", "Folders Last"), "folder") {
                let tiles = launcher.store.tiles
                launcher.store.arrange(tiles.filter { $0.isFolder == first } + tiles.filter { $0.isFolder != first })
            }
        }
        action(tr("移除空格", "Remove Gaps"), "rectangle.compress.vertical") { launcher.store.compact() }
        action(tr("解散所有檔案夾", "Dissolve All Folders"), "folder.badge.minus") {
            launcher.store.dissolve(Set(launcher.store.snapshot.tiles.filter(\.isFolder).map(\.id)))
        }
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc func showBackups() {
        guard let url = launcher?.store.directory else { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        } catch { NSAlert(error: error).runModal() }
    }

    @objc func exportFile() {
        guard let launcher, !launcher.records.isEmpty else { return }
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.json]
        dialog.nameFieldStringValue = "LaunchPad.json"
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do { try launcher.store.export(columns: columns, rows: rows).write(to: url, options: .atomic) }
        catch { NSAlert(error: error).runModal() }
    }

    @objc func importNative() {
        guard let file = LayoutReader.nativeURL, FileManager.default.isReadableFile(atPath: file.path) else {
            alert(title: tr("找不到原生版面", "No Apple layout found"),
                  message: tr("可改由「從檔案匯入」選取先前備份的 db。", "Use Import File to choose a saved db file."))
            return
        }
        importLayout(file)
    }

    @objc func importFile() {
        let dialog = NSOpenPanel()
        dialog.prompt = tr("預覽", "Preview")
        dialog.message = tr("選擇版面 JSON、原生 db 或 LaunchNext 的 Data.store。", "Select a layout JSON, Apple db or LaunchNext Data.store.")
        guard dialog.runModal() == .OK, let file = dialog.url else { return }
        importLayout(file)
    }

    private func importLayout(_ file: URL) {
        guard let launcher, !launcher.records.isEmpty else { return }
        do {
            var reader = LayoutReader(apps: launcher.records, capacity: columns * rows)
            let document = try reader.read(file)
            let matched = Set(document.tiles.flatMap(\.appIDs)).intersection(launcher.apps.keys).count
            guard matched > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let folders = document.tiles.filter(\.isFolder).count
            let warning = NSAlert()
            warning.messageText = tr("要匯入這份版面嗎？", "Import this layout?")
            warning.informativeText = tr("已對應 \(matched) 個 App，版面含 \(folders) 個檔案夾。匯入前將自動備份目前版面。",
                "Matched \(matched) apps. The layout contains \(folders) folders. A backup will be saved first.")
            warning.addButton(withTitle: tr("取消", "Cancel"))
            warning.addButton(withTitle: tr("匯入", "Import"))
            guard warning.runModal() == .alertSecondButtonReturn else { return }
            try launcher.store.restore(document, apps: launcher.records, columns: columns, rows: rows)
            if let columns = document.columns { defaults.set(columns, forKey: "columns") }
            if let rows = document.rows { defaults.set(rows, forKey: "rows") }
            launcher.lastOffset = 0
            launcher.restoreScroll = 0
            launcher.changeOrder(.manual)
            refreshPanel()
            onAppearanceChange?()
        } catch {
            alert(title: tr("無法匯入版面", "Couldn’t import layout"),
                  message: tr("請確認檔案格式與讀取權限，且至少有一個相符的 App。", "Check file format, access and whether any installed apps match.") + "\n" + error.localizedDescription)
        }
    }
}
