import AppKit

enum AppOrder: Int, CaseIterable {
    case manual, name, added, recent, frequent, color
    var title: String {
        switch self {
        case .manual: return tr("自訂", "Custom")
        case .name: return tr("名稱", "Name")
        case .added: return tr("加入日期", "Date added")
        case .recent: return tr("最近開啟", "Last opened")
        case .frequent: return tr("使用頻率", "Most used")
        case .color: return tr("圖像顏色", "Icon color")
        }
    }
}

extension Launcher {
    var order: AppOrder {
        get { AppOrder(rawValue: defaults.integer(forKey: "order")) ?? .manual }
        set { defaults.set(newValue.rawValue, forKey: "order") }
    }
    var vertical: Bool { !inFolder && defaults.bool(forKey: "vertical") }
    var freePlacement: Bool { defaults.bool(forKey: "freePlacement") && !inFolder && order == .manual }
    var compactWindow: Bool { defaults.bool(forKey: "compactWindow") }
    var includeDock: Bool { !compactWindow && defaults.bool(forKey: "coverDock") }
    var visibleRecords: [AppRecord] { records.filter { !store.hidden.contains($0.id) } }

    func markOpened(_ id: String) {
        var dates = defaults.dictionary(forKey: "opened") as? [String: Date] ?? [:]
        var counts = defaults.dictionary(forKey: "openCounts") as? [String: Int] ?? [:]
        dates[id] = Date()
        counts[id, default: 0] += 1
        defaults.set(dates, forKey: "opened")
        defaults.set(counts, forKey: "openCounts")
    }

    func sort(_ items: [Tile], by mode: AppOrder) -> [Tile] {
        guard mode != .manual else { return items }
        let dates = defaults.dictionary(forKey: "opened") as? [String: Date] ?? [:]
        let counts = defaults.dictionary(forKey: "openCounts") as? [String: Int] ?? [:]
        let keys = items.filter { !$0.isSpace }.map { tile -> (tile: Tile, title: String, rank: Double) in
            let members = tile.appIDs.compactMap { apps[$0] }
            let title = tile.title ?? members.first.map(store.name) ?? ""
            let rank: Double
            switch mode {
            case .added: rank = -(members.map(\.added).max() ?? .distantPast).timeIntervalSince1970
            case .recent:
                rank = -(members.map { max(dates[$0.id] ?? .distantPast, $0.lastUsed) }.max() ?? .distantPast).timeIntervalSince1970
            case .frequent: rank = -members.reduce(0.0) { $0 + Double(max($1.uses, counts[$1.id] ?? 0)) }
            case .color: rank = members.first.map { icons.hue($0) } ?? 2
            default: rank = 0
            }
            return (tile, title, rank)
        }
        return keys.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }.map(\.tile)
    }

    func changeOrder(_ mode: AppOrder) {
        order = mode
        lastHomePage = 0
        reloadLibrary()
    }

    func reloadLibrary() {
        cancelDrag()
        dismissFolder(redraw: false)
        selection = nil
        marked.removeAll()
        refreshOrder()
        filter()
    }

    func refreshOrder() {
        ordered = order == .manual ? nil : sort(store.tiles, by: order)
    }

    func dockMenu() -> NSMenu {
        let menu = NSMenu()
        let recent = defaults.bool(forKey: "recentDock")
        let dates = defaults.dictionary(forKey: "opened") as? [String: Date] ?? [:]
        let source = visibleRecords.filter { !recent || dates[$0.id] != nil || $0.lastUsed > .distantPast }
        let sorted = sort(source.map { .app($0.id) }, by: recent ? .recent : .name)
        for tile in sorted.prefix(recent ? 15 : sorted.count) {
            guard let app = apps[tile.id] else { continue }
            let item = CommandItem(store.name(app), "app") { [weak self] in self?.open(tile) }
            let image = icons.get(app).copy() as? NSImage
            image?.size = NSSize(width: 16, height: 16)
            item.image = image
            item.toolTip = app.url.path
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            menu.addItem(withTitle: tr("尚無項目", "No apps yet"), action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(CommandItem(tr("設定…", "Settings…"), "gearshape") { [weak self] in self?.onSettings?() })
        return menu
    }

    // The viewport remains in place while the document scrolls. The same grid
    // coordinates are used by dragging, keyboard selection and marquee selection.
    func renderStream(_ grid: Canvas) {
        let y = stream.documentVisibleRect.minY
        stream.frame = home.bounds
        stream.drawsBackground = false
        stream.hasVerticalScroller = true
        stream.scrollerStyle = .overlay
        stream.scrollerKnobStyle = .light
        stream.autohidesScrollers = true
        stream.verticalScrollElasticity = .automatic
        if stream.superview !== home { home.subviews = [stream] }
        stream.documentView = grid
        let offset = results != nil ? 0 : (restoreScroll ?? y)
        restoreScroll = nil
        scrollStream(to: offset)
    }

    func scrollStream(to value: CGFloat) {
        guard let doc = stream.documentView else { return }
        let limit = max(0, doc.bounds.height - stream.contentSize.height)
        stream.contentView.scroll(to: NSPoint(x: 0, y: min(limit, max(0, value))))
        stream.reflectScrolledClipView(stream.contentView)
    }

    func updateSelection() {
        for cell in cells {
            cell.selected = marked.contains(cell.tile.id) || cell.slot == selection
        }
        if let selection, let cell = cells.first(where: { $0.slot == selection }) {
            if vertical { scrollStream(to: cell.frame.midY - stream.contentSize.height / 2) }
            NSAccessibility.post(element: cell, notification: .focusedUIElementChanged)
        }
    }
}
