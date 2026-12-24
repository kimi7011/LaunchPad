import AppKit

@MainActor
final class BackgroundDrag {
    let origin: NSPoint
    let initial: Set<String>
    let selecting: Bool
    let box = Canvas()
    var previous: NSPoint
    var moved = false
    init(at point: NSPoint, initial: Set<String>, selecting: Bool) {
        origin = point
        previous = point
        self.initial = initial
        self.selecting = selecting
        box.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.19).cgColor
        box.layer?.borderColor = NSColor.white.withAlphaComponent(0.8).cgColor
        box.layer?.borderWidth = 1
        box.layer?.cornerRadius = 5
    }
}

@MainActor
final class DragState {
    let item: TileView
    let anchor: NSPoint
    let fromFolder: String?
    let ids: Set<String>
    var ghost: TileView?
    var longPress: Timer?
    var edgeTimer: Timer?
    var edge = 0
    var extraPage = false
    var free = false
    var position: NSPoint
    var justHeld = false
    var combine: String?
    var index: Int?
    let marker = Canvas()
    init(_ item: TileView, anchor: NSPoint, folder: String?, ids: Set<String>) {
        self.ids = ids
        self.item = item
        self.anchor = anchor
        self.fromFolder = folder
        self.position = anchor
        marker.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.85).cgColor
        marker.layer?.cornerRadius = 1.5
    }
}

extension Launcher: NSDraggingSource {
    func startBackgroundDrag(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        backgroundDrag = BackgroundDrag(at: p, initial: marked, selecting: event.modifierFlags.contains(.command))
    }

    func moveBackgroundDrag(_ event: NSEvent) {
        guard let state = backgroundDrag else { return }
        let p = convert(event.locationInWindow, from: nil)
        let a = state.origin
        guard state.moved || hypot(p.x - a.x, p.y - a.y) > 4 else { return }
        state.moved = true
        if state.selecting {
            let rect = NSRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(p.x - a.x), height: abs(p.y - a.y))
            state.box.frame = rect
            if state.box.superview == nil { addSubview(state.box) }
            selection = nil
            marked = state.initial
            for cell in cells where rect.intersects(cell.convert(cell.iconRect, to: self)) { marked.insert(cell.tile.id) }
            updateSelection()
        } else if vertical {
            scrollStream(to: stream.documentVisibleRect.minY + state.previous.y - p.y)
        } else if pages > 1 {
            pan(state.previous.x - p.x, finished: false, cancelled: false)
        }
        state.previous = p
    }

    func endBackgroundDrag(cancel: Bool) {
        guard let state = backgroundDrag else { return }
        backgroundDrag = nil
        state.box.removeFromSuperview()
        if state.selecting {
            if cancel { marked = state.initial; updateSelection() }
        } else if state.moved {
            if !vertical && pages > 1 { pan(0, finished: true, cancelled: cancel) }
        } else if !cancel {
            if !marked.isEmpty { marked.removeAll(); updateSelection() }
            else if isEditing { isEditing = false }
            else if inFolder {
                if !folderBox.frame.contains(state.origin) { dismissFolder() }
            } else { onDismiss?() }
        }
    }

    func startDrag(_ cell: TileView, event: NSEvent) {
        cancelDrag()
        if renaming { window?.makeFirstResponder(self) }
        let ids: Set<String> = marked.contains(cell.tile.id) ? marked : [cell.tile.id]
        let state = DragState(cell, anchor: convert(event.locationInWindow, from: nil), folder: folderID, ids: ids)
        dragging = state
        cell.alphaValue = 0.65
        if results == nil && !editing && !event.modifierFlags.contains(.command) {
            state.longPress = Timer.scheduledTimer(withTimeInterval: 0.52, repeats: false) { [weak self, weak state] _ in
                MainActor.assumeIsolated {
                    guard let self, let state, self.dragging === state, state.ghost == nil else { return }
                    self.isEditing = true
                    state.justHeld = true
                    state.item.alphaValue = 1
                }
            }
        }
    }

    func cancelDrag() {
        guard let state = dragging else { return }
        state.longPress?.invalidate()
        state.edgeTimer?.invalidate()
        state.item.alphaValue = 1
        state.ghost?.removeFromSuperview()
        state.marker.removeFromSuperview()
        dragging = nil
        for cell in cells {
            cell.dropTarget = false
            cell.alphaValue = 1
            cell.layer?.removeAnimation(forKey: "preview")
        }
        if state.extraPage { render() }
    }

    func drag(_ event: NSEvent) {
        guard let state = dragging else { return }
        let p = convert(event.locationInWindow, from: nil)
        state.position = p
        if state.ghost == nil {
            guard hypot(p.x - state.anchor.x, p.y - state.anchor.y) > 5 else { return }
            state.longPress?.invalidate()
            let ghost = makeCell(state.item.tile)
            ghost.frame = state.item.bounds
            ghost.jiggle = false
            addSubview(ghost)
            ghost.appear(from: 0.93)
            state.ghost = ghost
            for cell in cells where state.ids.contains(cell.tile.id) { cell.alphaValue = 0.25 }
        }
        if let ghost = state.ghost {
            ghost.setFrameOrigin(NSPoint(x: p.x - ghost.iconRect.midX, y: p.y - ghost.iconRect.midY))
        }
        if state.ids.count == 1, let app = apps[state.item.tile.id], nearDock(p) {
            let size = min(96, state.item.iconRect.width)
            let item = NSDraggingItem(pasteboardWriter: app.url as NSURL)
            item.setDraggingFrame(NSRect(x: p.x-size/2, y: p.y-size/2, width: size, height: size), contents: icons.get(app))
            cancelDrag()
            window?.level = .init(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
            beginDraggingSession(with: [item], event: event, source: self)
            return
        }
        updateTarget(state)
    }

    private func nearDock(_ point: NSPoint) -> Bool {
        if compactWindow { return !bounds.contains(point) }
        guard let screen = window?.screen else { return false }
        let safe = screen.visibleFrame
        let frame = screen.frame
        let left = safe.minX - frame.minX, right = frame.maxX - safe.maxX
        return point.y >= bounds.height - max(8, safe.minY - frame.minY + 5) ||
            (left > 0 && point.x < left + 6) || (right > 0 && point.x > bounds.width - right - 6)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.link, .copy] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDismiss?()
    }

    func updateTarget(_ state: DragState) {
        let p = state.position
        if inFolder && !folderBox.frame.insetBy(dx: -9, dy: -9).contains(p) { dismissFolder() }
        guard let grid = currentGrid, results == nil else { return }
        let local = grid.convert(p, from: self)
        let index = metrics.index(at: local, continuous: vertical)
        let slot = start + index
        let cellRect = metrics.cell(index)
        let visible = cells
        state.combine = nil
        state.index = nil
        state.marker.removeFromSuperview()
        for cell in visible where cell.dropTarget { cell.dropTarget = false }
        let point = viewport.convert(p, from: self)
        let distance = vertical ? point.y : point.x
        let width = vertical ? viewport.bounds.height : viewport.bounds.width
        let edge = distance < 27 ? -1 : (distance > width - 27 ? 1 : 0)
        if state.edge != edge {
            state.edgeTimer?.invalidate()
            state.edge = edge
            if edge != 0 {
                state.edgeTimer = Timer.scheduledTimer(withTimeInterval: vertical ? 0.06 : 0.57, repeats: true) { [weak self, weak state] _ in
                    MainActor.assumeIsolated {
                        guard let self, let state, self.dragging === state else { return }
                        if self.vertical {
                            self.scrollStream(to: self.stream.documentVisibleRect.minY + 26 * CGFloat(edge))
                        } else {
                            if !self.inFolder && self.order == .manual && edge == 1 && self.page == self.pageCount - 1 {
                                state.extraPage = true
                            }
                            self.go(to: self.page + edge)
                        }
                        self.updateTarget(state)
                    }
                }
            }
        }

        if !inFolder, let target = visible.first(where: { $0.slot == slot }),
           !state.ids.contains(target.tile.id), target.tile.id != state.fromFolder,
           abs(cellRect.midX - local.x) < metrics.iconSize * 0.34,
           abs(cellRect.minY + target.iconRect.midY - local.y) < metrics.iconSize * 0.34 {
            target.dropTarget = true
            state.combine = target.tile.id
            previewInsertion(nil, cells: visible, ids: state.ids)
            return
        }

        guard inFolder || order == .manual || state.fromFolder != nil else { return }
        let free = freePlacement || page >= pageCount || (tiles.indices.contains(slot) && tiles[slot].isSpace)
        state.free = free
        let insertion = free ? slot : min(tiles.count, slot + (local.x > cellRect.midX ? 1 : 0))
        let limit = vertical ? max(tiles.count, index) : metrics.capacity - 1
        let lineIndex = min(limit, max(0, insertion - start))
        let markerCell = metrics.cell(lineIndex)
        let x = insertion - start > limit ? markerCell.maxX : markerCell.minX
        state.marker.frame = NSRect(x: x - 1.5, y: markerCell.midY - metrics.iconSize * 0.41,
                                    width: 3, height: metrics.iconSize * 0.82)
        grid.addSubview(state.marker)
        let preceding = free ? 0 : tiles.prefix(insertion).filter { state.ids.contains($0.id) }.count
        state.index = insertion - preceding
        previewInsertion(free ? nil : insertion, cells: visible, ids: state.ids)
    }

    private func previewInsertion(_ index: Int?, cells: [TileView], ids: Set<String>) {
        guard !reduceMotion else { return }
        for cell in cells where !ids.contains(cell.tile.id) {
            let offset: CGFloat = cell.slot == index ? 8 : (cell.slot + 1 == index ? -8 : 0)
            guard let layer = cell.layer else { continue }
            if offset == 0 { layer.removeAnimation(forKey: "preview"); continue }
            if let old = layer.animation(forKey: "preview") as? CABasicAnimation, old.toValue as? CGFloat == offset { continue }
            let nudge = CABasicAnimation(keyPath: "transform.translation.x")
            nudge.fromValue = 0
            nudge.toValue = offset
            nudge.duration = 0.12
            nudge.fillMode = .forwards
            nudge.isRemovedOnCompletion = false
            layer.add(nudge, forKey: "preview")
        }
    }

    func drop(_ event: NSEvent) {
        guard let state = dragging else { return }
        let tile = state.item.tile
        if state.ghost == nil {
            cancelDrag()
            let point = state.item.convert(event.locationInWindow, from: nil)
            if state.item.bounds.contains(point) && !state.justHeld {
                if event.modifierFlags.contains(.command) {
                    selection = nil
                    if marked.remove(tile.id) == nil { marked.insert(tile.id) }
                    updateSelection()
                } else if isEditing && !tile.isFolder { isEditing = false }
                else { open(tile) }
            }
            return
        }
        state.position = convert(event.locationInWindow, from: nil)
        updateTarget(state)
        let targetPage = page
        let free = state.free
        cancelDrag()
        selection = nil
        marked.removeAll()
        if let target = state.combine {
            let created = apps[target] != nil
            let id = store.group(state.ids, into: target, title: tr("未命名檔案夾", "Untitled Folder"), free: freePlacement)
            refreshOrder()
            render()
            if created, let group = store.tiles.first(where: { $0.id == id }) { showFolder(group, rename: true) }
        } else if let index = state.index {
            if let from = state.fromFolder {
                if inFolder { store.moveInFolder(from, ids: state.ids, to: index) }
                else { store.extract(state.ids, from: from, to: index, free: free) }
            } else { store.move(Array(state.ids), to: index, free: free) }
            refreshOrder()
            page = targetPage
            render()
        } else { updateSelection() }
    }
}
