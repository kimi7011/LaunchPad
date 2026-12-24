import AppKit

final class CommandItem: NSMenuItem {
    private let invoke: () -> Void
    init(_ name: String, _ symbol: String, action: @escaping () -> Void) {
        invoke = action
        super.init(title: name, action: #selector(run), keyEquivalent: "")
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func run() { invoke() }
}

extension Launcher {
    func open(_ tile: Tile) {
        if tile.isFolder { showFolder(tile); return }
        guard let app = apps[tile.id] else { return }
        onDismiss?()
        NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            DispatchQueue.main.async {
                guard let error else { self?.markOpened(app.id); return }
                self?.onRefresh?()
                NSApp.activate()
                NSAlert(error: error).runModal()
            }
        }
    }

    func reveal(_ app: AppRecord) {
        onDismiss?()
        NSWorkspace.shared.activateFileViewerSelecting([app.url])
    }

    func contextMenu(_ cell: TileView, _ event: NSEvent) {
        let tile = cell.tile
        let menu = NSMenu()
        let ids: Set<String> = marked.contains(tile.id) ? marked : [tile.id]
        if ids.count == 1 {
            menu.addItem(CommandItem(tr("打開", "Open"), "arrow.up.right.square") { [weak self] in self?.open(tile) })
            if tile.isFolder {
                menu.addItem(CommandItem(tr("重新命名", "Rename"), "pencil") { [weak self] in self?.showFolder(tile, rename: true) })
            } else if let app = apps[tile.id] {
                menu.addItem(CommandItem(tr("在 Finder 中顯示", "Show in Finder"), "folder") { [weak self] in self?.reveal(app) })
                menu.addItem(CommandItem(tr("設定別名…", "Set Alias…"), "pencil") { [weak self] in self?.editAlias(app) })
            }
        } else {
            menu.addItem(withTitle: tr("已選取 \(ids.count) 個項目", "\(ids.count) items selected"), action: nil, keyEquivalent: "")
            menu.addItem(CommandItem(tr("新增檔案夾", "New Folder with Selection"), "folder.badge.plus") { [weak self] in
                self?.groupItems(ids, into: nil)
            })
        }
        let destinations = store.tiles.filter {
            $0.isFolder && $0.id != folderID && !ids.contains($0.id) && ids.isDisjoint(with: $0.appIDs)
        }
        if !destinations.isEmpty {
            let item = menu.addItem(withTitle: tr("移到檔案夾", "Move to Folder"), action: nil, keyEquivalent: "")
            let folders = NSMenu()
            for destination in destinations {
                folders.addItem(CommandItem(destination.title ?? "", "folder") { [weak self] in
                    self?.groupItems(ids, into: destination.id)
                })
            }
            item.submenu = folders
        }
        if let folderID {
            menu.addItem(CommandItem(tr("移出檔案夾", "Move Out of Folder"), "arrow.up.backward") { [weak self] in
                guard let self else { return }
                let index = self.store.tiles.firstIndex { $0.id == folderID } ?? 0
                self.store.extract(ids, from: folderID, to: index + 1)
                self.reloadLibrary()
            })
        }
        if store.tiles.contains(where: { ids.contains($0.id) && $0.isFolder }) {
            menu.addItem(CommandItem(tr("解散檔案夾", "Dissolve Folders"), "folder.badge.minus") { [weak self] in
                self?.store.dissolve(ids)
                self?.reloadLibrary()
            })
        }
        let appsToHide = Set(tiles.filter { ids.contains($0.id) }.flatMap(\.appIDs))
        menu.addItem(CommandItem(tr("隱藏 App", "Hide Apps"), "eye.slash") { [weak self] in
            self?.store.setHidden(appsToHide, true)
            self?.reloadLibrary()
        })
        if results == nil {
            menu.addItem(.separator())
            menu.addItem(CommandItem(isEditing ? tr("完成", "Done") : tr("整理 App", "Edit Apps"), "square.grid.3x3") {
                [weak self] in self?.isEditing.toggle()
            })
        }
        if ids.count == 1, let app = apps[tile.id], canTrash(app) {
            menu.addItem(CommandItem(tr("解除安裝…", "Uninstall…"), "trash") { [weak self] in self?.askToTrash(app) })
        }
        NSMenu.popUpContextMenu(menu, with: event, for: cell)
    }

    private func groupItems(_ ids: Set<String>, into target: String?) {
        let group = store.group(ids, into: target, title: tr("未命名檔案夾", "Untitled Folder"), free: freePlacement)
        reloadLibrary()
        if target == nil, let tile = store.tiles.first(where: { $0.id == group }) {
            search.reset()
            showFolder(tile, rename: true)
        }
    }

    private func editAlias(_ app: AppRecord) {
        let alert = NSAlert()
        alert.icon = icons.get(app)
        alert.messageText = app.name
        alert.informativeText = tr("別名只會顯示在 LaunchPad。清空即可恢復原名。", "Only used in LaunchPad. Leave blank to reset.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 285, height: 26))
        field.stringValue = store.aliases[app.id] ?? ""
        field.placeholderString = app.name
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: tr("儲存", "Save"))
        alert.addButton(withTitle: tr("取消", "Cancel")).keyEquivalent = "\u{1b}"
        guard runAlert(alert) == .alertFirstButtonReturn else { return }
        store.alias(app.id, name: field.stringValue)
        if inFolder { render() } else { reloadLibrary() }
    }

    private func runAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.window.level = .modalPanel
        hasModal = true
        NSApp.activate()
        let response = alert.runModal()
        hasModal = false
        window?.makeKeyAndOrderFront(nil)
        return response
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let sorts = NSMenu()
        for mode in AppOrder.allCases {
            let item = CommandItem(mode.title, "arrow.up.arrow.down") { [weak self] in self?.changeOrder(mode) }
            item.state = mode == order ? .on : .off
            sorts.addItem(item)
        }
        menu.addItem(withTitle: tr("排序", "Sort by"), action: nil, keyEquivalent: "").submenu = sorts
        let verticalMode = defaults.bool(forKey: "vertical")
        menu.addItem(CommandItem(verticalMode ? tr("改用橫向分頁", "Use Horizontal Pages") : tr("改用垂直捲動", "Use Vertical Scrolling"),
                                  verticalMode ? "rectangle.split.3x1" : "arrow.up.and.down") { [weak self] in
            self?.defaults.set(!verticalMode, forKey: "vertical")
            self?.reloadLibrary()
        })
        menu.addItem(.separator())
        menu.addItem(CommandItem(tr("重新掃描 App", "Refresh Apps"), "arrow.clockwise") { [weak self] in
            self?.icons.invalidate()
            self?.render()
            self?.onRefresh?()
        })
        menu.addItem(CommandItem(tr("LaunchPad 設定…", "LaunchPad Settings…"), "gearshape") { [weak self] in self?.onSettings?() })
        menu.addItem(CommandItem(tr("檢查更新…", "Check for Updates…"), "arrow.down.circle") { [weak self] in self?.onCheck?() })
        menu.addItem(CommandItem(tr("結束 LaunchPad", "Quit LaunchPad"), "power") { NSApp.terminate(nil) })
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    func canTrash(_ app: AppRecord) -> Bool {
        let url = app.url.standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        guard !app.bundleID.lowercased().hasPrefix("com.apple."), app.bundleID != Bundle.main.bundleIdentifier,
              url.pathExtension.lowercased() == "app", url.isFileURL,
              ["/Applications", home.path].contains(url.deletingLastPathComponent().path),
              url.resolvingSymlinksInPath().path == url.path,
              let bundle = Bundle(url: url), bundle.bundleIdentifier == app.bundleID,
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path)
        else { return false }
        return true
    }

    // Only exact matches under this user's Library. Never search by display name.
    func relatedFiles(_ app: AppRecord) -> [URL] {
        let id = app.bundleID
        guard canTrash(app), id.range(of: #"^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$"#, options: .regularExpression) != nil,
              records.filter({ $0.bundleID.caseInsensitiveCompare(id) == .orderedSame }).count == 1,
              NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { return [] }
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return ["Preferences/\(id).plist", "Caches/\(id)", "Application Support/\(id)", "Logs/\(id)",
                "HTTPStorages/\(id)", "Saved Application State/\(id).savedState", "WebKit/\(id)"].compactMap { path in
            let url = root.appendingPathComponent(path)
            guard url.resolvingSymlinksInPath().path == url.path, FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }
    }

    func askToTrash(_ app: AppRecord) {
        guard canTrash(app) else { return }
        let alert = NSAlert()
        alert.icon = icons.get(app)
        alert.messageText = tr("要將「\(app.name)」丟到垃圾桶嗎？", "Move “\(app.name)” to the Trash?")
        alert.informativeText = app.url.path
        let candidates = relatedFiles(app)
        let checks = candidates.map { url in
            let button = NSButton(checkboxWithTitle: (url.path as NSString).abbreviatingWithTildeInPath, target: nil, action: nil)
            button.state = .off
            button.toolTip = url.path
            button.lineBreakMode = .byTruncatingMiddle
            button.widthAnchor.constraint(lessThanOrEqualToConstant: 410).isActive = true
            return button
        }
        if !checks.isEmpty {
            alert.informativeText += tr("\n另可勾選相關檔案，可能含個人資料。", "\nOptional files below may contain personal data.")
            let stack = NSStackView(views: checks)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.frame.size = stack.fittingSize
            alert.accessoryView = stack
        }
        alert.addButton(withTitle: tr("取消", "Cancel"))
        alert.addButton(withTitle: tr("丟到垃圾桶", "Move to Trash")).hasDestructiveAction = true
        guard runAlert(alert) == .alertSecondButtonReturn, canTrash(app) else { return }
        let selected = zip(candidates, checks).compactMap { $1.state == .on ? $0 : nil }
        let verified = Set(relatedFiles(app))
        let extras = selected.filter(verified.contains)
        onDismiss?()
        NSWorkspace.shared.recycle([app.url]) { [weak self] moved, error in
            DispatchQueue.main.async {
                self?.onRefresh?()
                if let error { NSAlert(error: error).runModal(); return }
                guard moved[app.url] != nil, !extras.isEmpty else { return }
                let safe = extras.filter { $0.resolvingSymlinksInPath().path == $0.path }
                if !safe.isEmpty {
                    NSWorkspace.shared.recycle(safe) { _, error in
                        if let error { DispatchQueue.main.async { NSAlert(error: error).runModal() } }
                    }
                }
            }
        }
    }
}
