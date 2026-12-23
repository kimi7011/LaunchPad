import AppKit

@MainActor
final class DragState {
    let item: TileView
    let anchor: NSPoint
    let fromFolder: String?
    var ghost: TileView?
    var longPress: Timer?
    var edgeTimer: Timer?
    var edge = 0
    var position: NSPoint
    var justHeld = false
    var combine: String?
    var index: Int?
    let marker = Canvas()
    init(_ item: TileView, anchor: NSPoint, folder: String?) {
        self.item = item
        self.anchor = anchor
        self.fromFolder = folder
        self.position = anchor
        marker.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.85).cgColor
        marker.layer?.cornerRadius = 1.5
    }
}

extension Launcher {
    func startDrag(_ cell: TileView, event: NSEvent) {
        cancelDrag()
        if renaming { window?.makeFirstResponder(self) }
        let state = DragState(cell, anchor: convert(event.locationInWindow, from: nil), folder: folderID)
        dragging = state
        cell.alphaValue = 0.65
        if results == nil && !editing {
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
        cells.forEach { $0.dropTarget = false; $0.alphaValue = 1 }
    }

    func drag(_ event: NSEvent) {
        guard let state = dragging else { return }
        let p = convert(event.locationInWindow, from: nil)
        state.position = p
        if state.ghost == nil {
            guard hypot(p.x - state.anchor.x, p.y - state.anchor.y) > 5 else { return }
            state.longPress?.invalidate()
            guard results == nil else { cancelDrag(); return }
            let ghost = makeCell(state.item.tile)
            ghost.frame = state.item.bounds
            ghost.jiggle = false
            addSubview(ghost)
            ghost.appear(from: 0.93)
            state.ghost = ghost
            state.item.alphaValue = 0.25
        }
        if let ghost = state.ghost {
            ghost.setFrameOrigin(NSPoint(x: p.x - ghost.iconRect.midX, y: p.y - ghost.iconRect.midY))
        }
        updateTarget(state)
    }

    private func updateTarget(_ state: DragState) {
        let p = state.position
        if inFolder && !folderBox.frame.insetBy(dx: -9, dy: -9).contains(p) { dismissFolder() }
        let local = viewport.convert(p, from: self)
        let index = metrics.index(at: local)
        let cellRect = metrics.cell(index)
        let source = state.item.tile
        let visible = cells
        state.combine = nil
        state.index = nil
        state.marker.removeFromSuperview()
        for cell in visible where cell.dropTarget { cell.dropTarget = false }
        let localX = local.x
        let edge = localX < 27 ? -1 : (localX > viewport.bounds.width - 27 ? 1 : 0)
        if state.edge != edge {
            state.edgeTimer?.invalidate()
            state.edge = edge
            if edge != 0 {
                state.edgeTimer = Timer.scheduledTimer(withTimeInterval: 0.57, repeats: true) { [weak self, weak state] _ in
                    MainActor.assumeIsolated {
                        guard let self, let state, self.dragging === state else { return }
                        self.go(to: self.page + edge)
                        self.updateTarget(state)
                    }
                }
            }
        }

        if !inFolder, !source.isFolder, state.fromFolder == nil, visible.indices.contains(index) {
            let target = visible[index]
            let center = NSPoint(x: cellRect.midX, y: cellRect.minY + target.iconRect.midY)
            if target.tile.id != source.id && abs(center.x - local.x) < metrics.iconSize * 0.35
                && abs(center.y - local.y) < metrics.iconSize * 0.35 {
                target.dropTarget = true
                state.combine = target.tile.id
                return
            }
        }

        let after = local.x > cellRect.midX
        var insertion = min(tiles.count, start + index + (after ? 1 : 0))
        let lineIndex = min(metrics.capacity - 1, max(0, insertion - start))
        let markerCell = metrics.cell(lineIndex)
        let x = insertion - start >= metrics.capacity ? markerCell.maxX : markerCell.minX
        state.marker.frame = NSRect(x: x - 1.5, y: markerCell.midY - metrics.iconSize * 0.41,
                                    width: 3, height: metrics.iconSize * 0.82)
        currentGrid?.addSubview(state.marker)
        if let old = tiles.firstIndex(where: { $0.id == source.id }), old < insertion { insertion -= 1 }
        state.index = insertion
    }

    func drop(_ event: NSEvent) {
        guard let state = dragging else { return }
        let tile = state.item.tile
        if state.ghost == nil {
            cancelDrag()
            let point = state.item.convert(event.locationInWindow, from: nil)
            if state.item.bounds.contains(point) && !state.justHeld {
                if isEditing && !tile.isFolder { isEditing = false }
                else if event.modifierFlags.contains(.command), let app = apps[tile.id] { reveal(app) }
                else { open(tile) }
            }
            return
        }
        state.position = convert(event.locationInWindow, from: nil)
        updateTarget(state)
        cancelDrag()
        selection = nil
        if let target = state.combine {
            let created = apps[target] != nil
            store.combine(tile.id, into: target, title: tr("未命名檔案夾", "Untitled Folder"))
            render()
            if created, let group = store.tiles.first(where: { $0.isFolder && $0.appIDs.contains(tile.id) }) {
                showFolder(group, rename: true)
            }
        } else if let index = state.index {
            if let from = state.fromFolder {
                if inFolder { store.moveInFolder(from, appID: tile.id, to: index) }
                else { store.extract(tile.id, from: from, to: index) }
            } else { store.move(tile.id, to: index) }
            render()
        }
    }
}
