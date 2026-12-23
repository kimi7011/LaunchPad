import AppKit

/// Coordinates are in screen-local points, with the origin at the top left.
final class Launcher: Canvas, NSTextFieldDelegate {
    let wallpaper = Wallpaper()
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
        return results ?? store.tiles
    }
    var page: Int {
        get { inFolder ? folderPage : homePage }
        set { if inFolder { folderPage = newValue } else { homePage = newValue } }
    }
    var pages: Int { max(1, (tiles.count + metrics.capacity - 1) / metrics.capacity) }
    var start: Int { page * metrics.capacity }
    var viewport: Canvas { inFolder ? folderGrid : home }
    var dots: PageDots { inFolder ? folderDots : homeDots }
    var currentGrid: Canvas? { viewport.subviews.last as? Canvas }
    var cells: [TileView] { currentGrid?.subviews.compactMap { $0 as? TileView } ?? [] }
    var renaming: Bool { folderTitle.currentEditor() != nil }

    init(store: LayoutStore) {
        self.store = store
        super.init()
        addSubview(wallpaper)
        addSubview(stage)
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
        wallpaper.load(for: screen)
        stage.frame = bounds
        shade.frame = bounds
        let screenRect = screen.frame
        let safe = screen.visibleFrame.offsetBy(dx: -screenRect.minX, dy: -screenRect.minY)
        let top = max(bounds.height * 0.051, max(screen.safeAreaInsets.top, bounds.height - safe.maxY) + 11)
        let bottom = bounds.height - max(safe.minY, 38) - 3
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

    func ready() {
        window?.makeFirstResponder(search.field)
        search.update()
        stage.appear()
    }

    func finish() {
        cancelDrag()
        isEditing = false
        optionDown = false
        dismissFolder(redraw: false)
        scroll = ScrollState()
    }

    func updateApps(_ fresh: [AppRecord]) {
        guard dragging == nil, !hasModal, !fresh.isEmpty else { return }
        if records.count == fresh.count, zip(records, fresh).allSatisfy({
            $0.id == $1.id && $0.name == $1.name && $0.url == $1.url
        }) { return }
        records = fresh
        apps = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0) })
        store.reconcile(fresh)
        if inFolder && folder == nil { dismissFolder(redraw: false) }
        if results != nil { filter() } else { render() }
    }

    func reset() {
        dismissFolder(redraw: false)
        store.reset(records)
        homePage = 0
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
        if query.isEmpty {
            results = nil
            selection = nil
            homePage = min(lastHomePage, max(0, (store.tiles.count - 1) / homeMetrics.capacity))
        } else {
            if results == nil { lastHomePage = homePage }
            isEditing = false
            let q = query.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: .current)
            let words = q.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let matches = records.filter { app in words.allSatisfy { app.keywords.contains($0) } }
            func rank(_ a: AppRecord) -> Int {
                let name = a.name.lowercased()
                if name == q { return 0 }
                if name.hasPrefix(q) { return 1 }
                if a.url.deletingPathExtension().lastPathComponent.lowercased().hasPrefix(q) { return 2 }
                if name.contains(q) { return 3 }
                return 4
            }
            results = matches.sorted { rank($0) < rank($1) }.map { .app($0.id) }
            homePage = 0
            selection = matches.isEmpty ? nil : 0
        }
        render()
    }
    var lastHomePage = 0

    func makeCell(_ tile: Tile) -> TileView {
        let app = apps[tile.id]
        let label = tile.title ?? app?.name ?? ""
        let images = tile.appIDs.prefix(9).compactMap { apps[$0] }.map { icons.get($0) }
        let cell = TileView(tile: tile, label: label, images: images, metrics: metrics,
                            canRemove: app.map(canTrash) ?? false)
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
        if dragging?.ghost != nil && tile.id == dragging?.item.tile.id { cell.alphaValue = 0.25 }
        return cell
    }

    func makeGrid(_ number: Int) -> Canvas {
        let grid = Canvas()
        grid.frame = viewport.bounds
        let first = number * metrics.capacity
        for (i, tile) in tiles.dropFirst(first).prefix(metrics.capacity).enumerated() {
            let cell = makeCell(tile)
            cell.selected = first + i == selection
            cell.frame = metrics.cell(i)
            grid.addSubview(cell)
        }
        return grid
    }

    func render() {
        scroll = ScrollState()
        page = min(pages - 1, max(0, page))
        viewport.subviews = [makeGrid(page)]
        updateChrome()
    }

    func updateChrome() {
        if !inFolder && results == nil { lastHomePage = homePage }
        let center = inFolder ? NSPoint(x: folderBox.bounds.midX, y: folderGrid.frame.maxY + 12)
                             : NSPoint(x: home.frame.midX, y: home.frame.maxY + 15)
        dots.configure(pages: pages, page: page, center: center)
        message.isHidden = !tiles.isEmpty
        message.stringValue = records.isEmpty ? tr("正在載入…", "Loading…") : tr("找不到結果", "No Results")
    }

    func updateJiggle() {
        cells.forEach { $0.jiggle = editing }
    }

    func showFolder(_ tile: Tile, rename: Bool = false) {
        guard tile.isFolder, !inFolder else { return }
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
        if redraw { render() }
    }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if renaming { window?.makeFirstResponder(self); return }
        if isEditing { isEditing = false; return }
        if inFolder {
            if !folderBox.frame.contains(convert(event.locationInWindow, from: nil)) { dismissFolder() }
        } else { onDismiss?() }
    }
}
