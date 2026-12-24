import AppKit

/// Coordinates are in screen-local points, with the origin at the top left.
final class Launcher: Canvas, NSTextFieldDelegate {
    let wallpaper = Wallpaper()
    let glass = GlassBackground()
    let stream = NSScrollView()
    let defaults: UserDefaults
    var ordered: [Tile]?
    var marked = Set<String>()
    var restoreScroll: CGFloat?
    var lastOffset: CGFloat = 0
    var backgroundDrag: BackgroundDrag?
    var onCheck: (() -> Void)?
    let stage = Canvas()
    let search = SearchBar()
    let home = Canvas()
    let homeDots = PageDots()
    let shade = Canvas()
    let backdrop = FolderBackdrop()
    let folderBox = Canvas()
    let folderTitle = NSTextField()
    let folderGrid = Canvas()
    let folderDots = PageDots()
    let message = NSTextField(labelWithString: "")
    let icons = AppIcons()
    let store: LayoutStore
    var apps = [String: AppRecord]()
    var records = [AppRecord]()
    var columns = 7, rows = 5
    var homePage = 0, folderPage = 0
    var folderID: String?
    var selection: Int?
    var results: [Tile]?
    var dragging: DragState?
    var isEditing = false { didSet { updateJiggle() } }
    var optionDown = false { didSet { updateJiggle() } }
    var hasModal = false
    var editing: Bool { isEditing || optionDown }
    var onDismiss: (() -> Void)?
    var onSettings: (() -> Void)?
    var onRefresh: (() -> Void)?
    var homeMetrics = GridMetrics(area: .zero, columns: 7, rows: 5)
    var folderMetrics = GridMetrics(area: .zero, columns: 7, rows: 3)
    var scroll = ScrollState()

    var folder: Tile? { folderID.flatMap { id in store.tiles.first { $0.id == id } } }
    var inFolder: Bool { folderID != nil }
    var metrics: GridMetrics { inFolder ? folderMetrics : homeMetrics }
    var tiles: [Tile] {
        if let folder { return folder.appIDs.map(Tile.app) }
        return results ?? ordered ?? store.tiles
    }
    var page: Int {
        get { inFolder ? folderPage : homePage }
        set { if inFolder { folderPage = newValue } else { homePage = newValue } }
    }
    var pageCount: Int { max(1, (tiles.count + metrics.capacity - 1) / metrics.capacity) }
    var pages: Int { pageCount + (dragging?.extraPage == true && !inFolder ? 1 : 0) }
    var start: Int { vertical ? 0 : page * metrics.capacity }
    var viewport: Canvas { inFolder ? folderGrid : home }
    var dots: PageDots { inFolder ? folderDots : homeDots }
    var currentGrid: Canvas? { vertical ? stream.documentView as? Canvas : viewport.subviews.last as? Canvas }
    var cells: [TileView] { currentGrid?.subviews.compactMap { $0 as? TileView } ?? [] }
    var renaming: Bool { folderTitle.currentEditor() != nil }

    init(store: LayoutStore, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.store = store
        super.init()
        addSubview(wallpaper)
        addSubview(glass)
        addSubview(stage)
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        lastHomePage = max(0, defaults.integer(forKey: "page"))
        lastOffset = CGFloat(defaults.double(forKey: "offset"))
        stage.addSubview(home)
        stage.addSubview(search)
        stage.addSubview(homeDots)
        stage.addSubview(message)
        stage.addSubview(backdrop)
        backdrop.isHidden = true
        stage.addSubview(shade)
        home.layer?.masksToBounds = true
        folderGrid.layer?.masksToBounds = true
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.38).cgColor
        shade.isHidden = true
        shade.addSubview(folderBox)
        folderBox.layer?.cornerRadius = 32
        folderBox.layer?.cornerCurve = .continuous
        folderBox.layer?.masksToBounds = true
        folderBox.layer?.backgroundColor = NSColor(white: 0.36, alpha: 0.64).cgColor
        folderBox.layer?.borderWidth = 1
        folderBox.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .withinWindow
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.state = .active
        effect.autoresizingMask = [.width, .height]
        folderBox.addSubview(effect)
        folderBox.addSubview(folderGrid)
        folderBox.addSubview(folderDots)
        shade.addSubview(folderTitle)
        folderTitle.isBezeled = false
        folderTitle.drawsBackground = false
        folderTitle.focusRingType = .none
        folderTitle.font = .systemFont(ofSize: 29, weight: .regular)
        folderTitle.textColor = .white
        folderTitle.alignment = .center
        folderTitle.cell?.usesSingleLineMode = true
        folderTitle.cell?.isScrollable = true
        folderTitle.setAccessibilityLabel(tr("檔案夾名稱", "Folder name"))
        folderTitle.delegate = self
        message.alignment = .center
        message.font = .systemFont(ofSize: 25, weight: .regular)
        message.textColor = .white.withAlphaComponent(0.88)
        search.field.delegate = self
        search.onClear = { [weak self] in self?.filter() }
        homeDots.select = { [weak self] in self?.go(to: $0) }
        folderDots.select = homeDots.select
        appearance = NSAppearance(named: .darkAqua)
    }

    func prepare(for screen: NSScreen, columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        wallpaper.frame = bounds
        let useGlass = defaults.bool(forKey: "glass")
        wallpaper.isHidden = useGlass
        glass.isHidden = !useGlass
        layer?.cornerRadius = compactWindow ? 30 : 0
        glass.frame = bounds
        let intensity = defaults.object(forKey: "glassStrength") as? Int ?? 50
        if useGlass { glass.configure(strength: intensity, compact: compactWindow) }
        if !useGlass { wallpaper.load(for: screen, blur: defaults.object(forKey: "blur") as? Int ?? 15) }
        icons.refreshIfNeeded()
        refreshOrder()
        let mode = defaults.integer(forKey: "returnMode")
        let delay = max(1, defaults.object(forKey: "delay") as? Int ?? 60)
        if mode == 1 || (mode == 2 && Date().timeIntervalSince1970 - defaults.double(forKey: "closed") > Double(delay)) {
            lastHomePage = 0
            lastOffset = 0
        }
        restoreScroll = lastOffset
        results = nil
        stage.frame = bounds
        shade.frame = bounds
        let screenRect = screen.frame
        var safe = compactWindow || includeDock ? bounds : screen.visibleFrame.offsetBy(dx: -screenRect.minX, dy: -screenRect.minY)
        let maxWidth = min(2000, CGFloat(columns) * 260)
        if safe.width > maxWidth { safe = safe.insetBy(dx: (safe.width - maxWidth) / 2, dy: 0) }
        let top = compactWindow ? 21 : max(bounds.height * 0.051, max(screen.safeAreaInsets.top, bounds.height - safe.maxY) + 11)
        let bottom = bounds.height - (compactWindow ? 10 : max(safe.minY, 38) + 3)
        let w = max(188, min(258, safe.width * 0.16))
        search.frame = NSRect(x: safe.midX - w/2, y: top, width: w, height: 25).integral
        let inset = floor(safe.width * 0.062)
        let y = search.frame.maxY + 8
        let gridHeight = max(150, bottom - y - 36)
        home.frame = NSRect(x: safe.minX, y: y, width: safe.width, height: gridHeight).integral
        let gridArea = home.bounds.insetBy(dx: inset, dy: 0)
        homeMetrics = GridMetrics(area: gridArea, columns: columns, rows: rows)
        message.frame = NSRect(x: safe.minX, y: home.frame.midY - 18, width: safe.width, height: 40)

        let fh = min(gridHeight - 12, homeMetrics.height * 3 + 48)
        let fw = min(safe.width - 32, gridArea.width + 42)
        folderBox.frame = NSRect(x: safe.midX - fw/2, y: home.frame.midY - fh/2 + 14, width: fw, height: fh).integral
        folderBox.subviews.first?.frame = folderBox.bounds
        folderTitle.frame = NSRect(x: safe.midX - fw/3, y: folderBox.frame.minY - 57, width: fw * 2/3, height: 44).integral
        folderGrid.frame = NSRect(x: 0, y: 16, width: fw, height: fh - 48).integral
        folderMetrics = GridMetrics(area: folderGrid.bounds.insetBy(dx: 21, dy: 0), columns: columns, rows: 3)
        dismissFolder(redraw: false)
        search.reset()
    }

    func ready(animate: Bool = true) {
        window?.makeFirstResponder(search.field)
        search.update()
        if animate { stage.appear() }
    }

    func finish() {
        cancelDrag()
        endBackgroundDrag(cancel: true)
        marked.removeAll()
        if results == nil && defaults.bool(forKey: "vertical") { lastOffset = stream.documentVisibleRect.minY }
        defaults.set(lastHomePage, forKey: "page")
        defaults.set(Double(lastOffset), forKey: "offset")
        defaults.set(Date().timeIntervalSince1970, forKey: "closed")
        isEditing = false
        optionDown = false
        dismissFolder(redraw: false)
        scroll = ScrollState()
    }

    func updateApps(_ fresh: [AppRecord]) {
        guard dragging == nil, backgroundDrag == nil, !hasModal, !fresh.isEmpty else { return }
        if records.count == fresh.count, zip(records, fresh).allSatisfy({
            $0.id == $1.id && $0.name == $1.name && $0.url == $1.url && $0.lastUsed == $1.lastUsed && $0.uses == $1.uses && $0.added == $1.added
        }) { return }
        let firstLoad = records.isEmpty
        records = fresh
        apps = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0) })
        store.reconcile(fresh)
        refreshOrder()
        if firstLoad && results == nil {
            homePage = lastHomePage
            restoreScroll = lastOffset
        }
        if inFolder && folder == nil { dismissFolder(redraw: false) }
        if results != nil { filter() } else { render() }
    }

    func reset() {
        dismissFolder(redraw: false)
        store.reset(records)
        homePage = 0
        lastHomePage = 0
        restoreScroll = 0
        marked.removeAll()
        order = .manual
        refreshOrder()
        search.reset()
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === search.field {
            search.update()
            filter()
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === folderTitle { saveTitle() }
    }

    func filter() {
        let query = search.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        marked.removeAll()
        if query.isEmpty {
            if results != nil { restoreScroll = lastOffset }
            results = nil
            selection = nil
            homePage = min(lastHomePage, max(0, (tiles.count - 1) / homeMetrics.capacity))
        } else {
            if results == nil {
                lastHomePage = homePage
                if vertical { lastOffset = stream.documentVisibleRect.minY }
            }
            isEditing = false
            let words = SearchText.fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let matches = visibleRecords.compactMap { app -> (AppRecord, Int)? in
                guard let score = app.score(words, alias: store.aliases[app.id]) else { return nil }
                return (app, score)
            }.sorted { $0.1 < $1.1 }
            results = matches.map { .app($0.0.id) }
            homePage = 0
            selection = matches.isEmpty ? nil : 0
        }
        render()
    }
    var lastHomePage = 0

    func makeCell(_ tile: Tile) -> TileView {
        let app = apps[tile.id]
        let label = tile.title ?? app.map(store.name) ?? ""
        let images = tile.appIDs.prefix(9).compactMap { apps[$0] }.map { icons.get($0) }
        let cell = TileView(tile: tile, label: label, images: images, metrics: metrics,
                            canRemove: app.map(canTrash) ?? false)
        cell.showsLabel = !defaults.bool(forKey: tile.isFolder ? "hideFolderLabels" : "hideAppLabels")
        cell.onPress = { [weak self] in self?.open(tile) }
        cell.onMouse = { [weak self, weak cell] event, remove in
            guard let self, let cell else { return }
            if remove, let app { self.askToTrash(app) }
            else { self.startDrag(cell, event: event) }
        }
        cell.onMenu = { [weak self, weak cell] event in
            if let cell { self?.contextMenu(cell, event) }
        }
        cell.jiggle = editing
        if dragging?.ghost != nil && dragging?.ids.contains(tile.id) == true { cell.alphaValue = 0.25 }
        return cell
    }

    func makeGrid(_ number: Int) -> Canvas {
        let grid = Canvas()
        grid.frame = viewport.bounds
        let first = vertical ? 0 : number * metrics.capacity
        if vertical {
            let lineCount = (tiles.count + columns - 1) / columns
            grid.frame.size.height = max(grid.bounds.height, ceil(CGFloat(lineCount) * metrics.height))
        }
        for (i, tile) in tiles.dropFirst(first).prefix(vertical ? tiles.count : metrics.capacity).enumerated() where !tile.isSpace {
            let cell = makeCell(tile)
            cell.slot = first + i
            cell.selected = cell.slot == selection || marked.contains(tile.id)
            cell.frame = metrics.cell(i)
            grid.addSubview(cell)
        }
        return grid
    }

    func render() {
        scroll = ScrollState()
        page = min(pages - 1, max(0, page))
        if vertical { renderStream(makeGrid(0)) }
        else {
            if !inFolder { stream.documentView = nil }
            viewport.subviews = [makeGrid(page)]
        }
        updateChrome()
    }

    func updateChrome() {
        if !inFolder && results == nil && !records.isEmpty && dragging == nil { lastHomePage = homePage }
        let center = inFolder ? NSPoint(x: folderBox.bounds.midX, y: folderGrid.frame.maxY + 12)
                             : NSPoint(x: home.frame.midX, y: home.frame.maxY + 15)
        dots.configure(pages: pages, page: page, center: center)
        if vertical { dots.isHidden = true }
        message.isHidden = !tiles.isEmpty
        message.stringValue = records.isEmpty ? tr("正在載入…", "Loading…") : tr("找不到結果", "No Results")
    }

    func updateJiggle() {
        cells.forEach { $0.jiggle = editing }
    }

    func showFolder(_ tile: Tile, rename: Bool = false) {
        guard tile.isFolder, !inFolder else { return }
        marked.removeAll()
        selection = nil
        cells.forEach { $0.selected = false }
        backdrop.soften(cells, over: home)
        backdrop.isHidden = false
        home.isHidden = true
        homeDots.isHidden = true
        search.isHidden = true
        folderID = tile.id
        folderPage = 0
        folderTitle.stringValue = tile.title ?? ""
        shade.isHidden = false
        window?.makeFirstResponder(self)
        render()
        folderBox.appear(from: 0.91)
        if rename { folderTitle.selectText(nil) }
    }

    private func saveTitle() {
        guard let folder else { return }
        let new = String(folderTitle.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        if !new.isEmpty && new != folder.title { store.rename(folder.id, to: new) }
        folderTitle.stringValue = self.folder?.title ?? ""
    }

    func dismissFolder(redraw: Bool = true) {
        guard inFolder else { return }
        saveTitle()
        backdrop.isHidden = true
        backdrop.image = nil
        home.isHidden = false
        search.isHidden = false
        window?.makeFirstResponder(search.field)
        folderID = nil
        shade.isHidden = true
        selection = nil
        folderGrid.subviews = []
        search.update()
        if redraw {
            refreshOrder()
            render()
            if dragging == nil { home.appear(from: 1.025, duration: 0.14) }
        }
    }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if renaming { window?.makeFirstResponder(self); return }
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        startBackgroundDrag(event)
    }
}
