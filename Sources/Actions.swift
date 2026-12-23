import AppKit

private final class CommandItem: NSMenuItem {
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
            guard let error else { return }
            DispatchQueue.main.async {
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
        menu.addItem(CommandItem(tr("打開", "Open"), "arrow.up.right.square") { [weak self] in self?.open(tile) })
        if tile.isFolder {
            menu.addItem(CommandItem(tr("重新命名", "Rename"), "pencil") { [weak self] in self?.showFolder(tile, rename: true) })
        } else if let app = apps[tile.id] {
            menu.addItem(CommandItem(tr("在 Finder 中顯示", "Show in Finder"), "folder") { [weak self] in self?.reveal(app) })
            if let folderID {
                menu.addItem(CommandItem(tr("移出檔案夾", "Move Out of Folder"), "arrow.up.backward") { [weak self] in
                    guard let self else { return }
                    let index = self.store.tiles.firstIndex { $0.id == folderID } ?? 0
                    self.store.extract(app.id, from: folderID, to: index + 1)
                    self.dismissFolder()
                })
            }
            if canTrash(app) {
                menu.addItem(CommandItem(tr("丟到垃圾桶…", "Move to Trash…"), "trash") { [weak self] in self?.askToTrash(app) })
            }
        }
        if results == nil {
            menu.addItem(.separator())
            menu.addItem(CommandItem(isEditing ? tr("完成", "Done") : tr("整理 App", "Edit Apps"), "square.grid.3x3") {
                [weak self] in self?.isEditing.toggle()
            })
        }
        NSMenu.popUpContextMenu(menu, with: event, for: cell)
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(CommandItem(tr("重新掃描 App", "Refresh Apps"), "arrow.clockwise") { [weak self] in self?.onRefresh?() })
        menu.addItem(CommandItem(tr("LunchPad 設定…", "LunchPad Settings…"), "gearshape") { [weak self] in self?.onSettings?() })
        menu.addItem(CommandItem(tr("結束 LunchPad", "Quit LunchPad"), "power") { NSApp.terminate(nil) })
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // Match Launchpad's limited delete affordance. Never remove system apps, nested
    // components, symbolic links, or software lacking an App Store receipt.
    func canTrash(_ app: AppRecord) -> Bool {
        let url = app.url.standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        let allowed = ["/Applications", home.path]
        guard !app.id.hasPrefix("com.apple."), url.pathExtension.lowercased() == "app",
              allowed.contains(url.deletingLastPathComponent().path),
              url.resolvingSymlinksInPath().path == url.path else { return false }
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
    }

    func askToTrash(_ app: AppRecord) {
        guard canTrash(app) else { return }
        let alert = NSAlert()
        alert.icon = icons.get(app)
        alert.messageText = tr("要將「\(app.name)」丟到垃圾桶嗎？", "Move “\(app.name)” to the Trash?")
        alert.informativeText = tr("這會從 Mac 上移除這個 App。\n", "This removes the app from this Mac.\n") + app.url.path
        alert.addButton(withTitle: tr("取消", "Cancel"))
        alert.addButton(withTitle: tr("丟到垃圾桶", "Move to Trash")).hasDestructiveAction = true
        alert.window.level = .modalPanel
        hasModal = true
        NSApp.activate()
        let response = alert.runModal()
        hasModal = false
        window?.makeKeyAndOrderFront(nil)
        guard response == .alertSecondButtonReturn, canTrash(app) else { return }
        onDismiss?()
        NSWorkspace.shared.recycle([app.url]) { [weak self] _, error in
            DispatchQueue.main.async {
                self?.onRefresh?()
                if let error { NSAlert(error: error).runModal() }
            }
        }
    }
}
