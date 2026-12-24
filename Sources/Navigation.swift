import AppKit
import Carbon.HIToolbox

final class LauncherPanel: NSPanel {
    private var magnification: CGFloat = 0
    private var didSpread = false
    var suppressMagnificationUntil: TimeInterval = 0
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var launcher: Launcher? { contentView as? Launcher }

    init(launcher: Launcher) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        contentView = launcher
        title = "LaunchPad"
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isReleasedWhenClosed = false
        isMovable = false
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        if let launcher, !launcher.hasModal {
            switch event.type {
            case .keyDown:
                if launcher.handleKey(event) { return }
            case .flagsChanged:
                launcher.optionDown = event.modifierFlags.contains(.option)
            case .leftMouseDragged where launcher.backgroundDrag != nil:
                launcher.moveBackgroundDrag(event); return
            case .leftMouseUp where launcher.backgroundDrag != nil:
                launcher.endBackgroundDrag(cancel: false); return
            case .otherMouseDown where event.buttonNumber == 3 || event.buttonNumber == 4:
                launcher.pageBy(event.buttonNumber == 3 ? -1 : 1); return
            case .leftMouseDragged where launcher.dragging != nil:
                launcher.drag(event); return
            case .leftMouseUp where launcher.dragging != nil:
                launcher.drop(event); return
            case .scrollWheel:
                launcher.wheel(event); return
            case .swipe where abs(event.deltaX) > 0:
                if launcher.dragging == nil { launcher.go(to: launcher.page + (event.deltaX < 0 ? 1 : -1)) }
                return
            case .magnify:
                guard event.timestamp >= suppressMagnificationUntil, launcher.dragging == nil else { return }
                if event.phase.contains(.began) { magnification = 0; didSpread = false }
                magnification += event.magnification
                if magnification >= 0.18 && !didSpread {
                    didSpread = true
                    if launcher.inFolder { launcher.dismissFolder() } else { launcher.onDismiss?() }
                }
                if !event.phase.intersection([.ended, .cancelled]).isEmpty {
                    magnification = 0
                    didSpread = false
                }
                return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

@MainActor
final class ScrollState {
    var delta: CGFloat = 0
    var direction = 0
    var adjacent: Canvas?
    var current: Canvas?
    var lastStep: TimeInterval = 0
}

extension Launcher {
    func handleKey(_ event: NSEvent) -> Bool {
        let key = Int(event.keyCode)
        let cmd = event.modifierFlags.contains(.command)
        if (window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        if backgroundDrag != nil {
            if key == kVK_Escape { endBackgroundDrag(cancel: true) }
            return true
        }
        if dragging != nil {
            if key == kVK_Escape { cancelDrag() }
            return true
        }
        if renaming {
            if key == kVK_Escape { folderTitle.stringValue = folder?.title ?? "" }
            if [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape].contains(key) {
                window?.makeFirstResponder(self)
                return true
            }
            return false
        }
        if cmd {
            switch key {
            case kVK_ANSI_Comma: onSettings?()
            case kVK_ANSI_Q: NSApp.terminate(nil)
            case kVK_ANSI_W: onDismiss?()
            case kVK_ANSI_R: icons.invalidate(); render(); onRefresh?()
            case kVK_ANSI_A where search.empty:
                marked = Set(tiles.filter { !$0.isSpace }.map(\.id))
                selection = nil
                updateSelection()
            case kVK_ANSI_F:
                if inFolder { dismissFolder() }
                search.field.selectText(nil)
            case kVK_RightArrow: pageBy(1)
            case kVK_LeftArrow: pageBy(-1)
            case kVK_Return, kVK_ANSI_KeypadEnter:
                if let selection, tiles.indices.contains(selection), let app = apps[tiles[selection].id] { reveal(app) }
            default: return false
            }
            return true
        }
        switch key {
        case kVK_Escape:
            if !marked.isEmpty { marked.removeAll(); updateSelection() }
            else if isEditing { isEditing = false }
            else if inFolder { dismissFolder() }
            else if !search.empty { search.reset() }
            else { onDismiss?() }
        case kVK_RightArrow: navigate(1)
        case kVK_LeftArrow: navigate(-1)
        case kVK_UpArrow: navigate(-metrics.columns)
        case kVK_DownArrow: navigate(metrics.columns)
        case kVK_Tab: navigate(event.modifierFlags.contains(.shift) ? -1 : 1)
        case kVK_PageUp: pageBy(-1)
        case kVK_PageDown: pageBy(1)
        case kVK_Home: go(to: 0)
        case kVK_End: go(to: pages - 1)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let index = selection ?? tiles.indices.dropFirst(start).first(where: { !tiles[$0].isSpace }),
               tiles.indices.contains(index) {
                let tile = tiles[index]
                open(tile)
                if tile.isFolder && inFolder { selection = 0; updateSelection() }
            }
        case kVK_Delete, kVK_ForwardDelete:
            if editing, let selection, tiles.indices.contains(selection), let app = apps[tiles[selection].id] {
                askToTrash(app)
            } else { return false }
        default:
            if let chars = event.characters, !chars.isEmpty, !event.modifierFlags.contains(.control),
               chars.rangeOfCharacter(from: .controlCharacters) == nil {
                if inFolder { dismissFolder() }
                if search.field.currentEditor() == nil { window?.makeFirstResponder(search.field) }
            }
            return false
        }
        return true
    }

    func navigate(_ step: Int) {
        let items = tiles
        guard !items.isEmpty else { return }
        marked.removeAll()
        let origin = selection ?? start
        var index = selection == nil ? start : max(0, min(items.count - 1, origin + step))
        let direction = selection == nil || step > 0 ? 1 : -1
        while items.indices.contains(index) && items[index].isSpace { index += direction }
        guard items.indices.contains(index) else { return }
        let destination = index / metrics.capacity
        if !vertical && destination != page { go(to: destination) }
        selection = index
        updateSelection()
    }

    func pageBy(_ step: Int) {
        if vertical {
            scrollStream(to: stream.documentVisibleRect.minY + CGFloat(step) * stream.contentSize.height)
        } else {
            go(to: page + step)
        }
        if let state = dragging, state.ghost != nil { updateTarget(state) }
    }

    func wheel(_ event: NSEvent) {
        if vertical {
            stream.scrollWheel(with: event)
            if let state = dragging, state.ghost != nil { updateTarget(state) }
            return
        }
        guard pages > 1, event.momentumPhase.isEmpty else { return }
        let horizontal = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
        let dx = -(horizontal ? event.scrollingDeltaX : event.scrollingDeltaY)
        if !event.hasPreciseScrollingDeltas || event.phase.isEmpty || dragging != nil {
            if abs(dx) > 0 && event.timestamp - scroll.lastStep > 0.29 {
                pageBy(dx > 0 ? 1 : -1)
                scroll.lastStep = event.timestamp
            }
            return
        }

        if event.phase.contains(.began) { stopScroll() }
        pan(dx, finished: !event.phase.intersection([.ended, .cancelled]).isEmpty, cancelled: event.phase.contains(.cancelled))
    }

    func pan(_ dx: CGFloat, finished: Bool, cancelled: Bool) {
        scroll.delta += dx
        let direction = scroll.delta > 0 ? 1 : -1
        let canGo = (0..<pages).contains(page + direction)
        let distance = min(abs(scroll.delta), viewport.bounds.width)
        if scroll.direction != direction {
            scroll.adjacent?.removeFromSuperview()
            scroll.adjacent = nil
            scroll.direction = direction
            scroll.current = currentGrid
            if canGo && !reduceMotion {
                let new = makeGrid(page + direction)
                scroll.adjacent = new
                viewport.addSubview(new)
            }
        }
        if !reduceMotion {
            let offset = -CGFloat(direction) * (canGo ? distance : min(40, distance * 0.15))
            scroll.current?.setFrameOrigin(NSPoint(x: offset, y: 0))
            scroll.adjacent?.setFrameOrigin(NSPoint(x: offset + CGFloat(direction) * viewport.bounds.width, y: 0))
        }
        if finished {
            let enough = distance > min(65, viewport.bounds.width * 0.07)
            if !cancelled && enough && canGo { go(to: page + direction) }
            else { stopScroll() }
        }
    }

    func stopScroll() {
        let state = scroll
        scroll = ScrollState()
        guard let old = state.current else { return }
        let end = CGFloat(state.direction) * viewport.bounds.width
        slide(old, to: 0, remove: false)
        if let other = state.adjacent { slide(other, to: end, remove: true) }
        // Keep the interactive grid as the last view for hit testing and keyboard focus.
        viewport.addSubview(old, positioned: .above, relativeTo: nil)
    }

    func go(to next: Int) {
        if vertical { scrollStream(to: CGFloat(next) * stream.contentSize.height); return }
        guard (0..<pages).contains(next), next != page else { return }
        let dir = CGFloat(next > page ? 1 : -1)
        let travel = viewport.bounds.width * dir
        let old = scroll.current ?? currentGrid
        let arriving = scroll.direction == Int(dir) ? scroll.adjacent : nil
        if arriving == nil { scroll.adjacent?.removeFromSuperview() }
        scroll = ScrollState()
        selection = results == nil ? nil : next * metrics.capacity
        page = next
        updateChrome()
        let new = arriving ?? makeGrid(next)
        if arriving == nil {
            new.setFrameOrigin(NSPoint(x: travel, y: 0))
            viewport.addSubview(new)
        }
        updateSelection()
        if let old { slide(old, to: -travel, remove: true) }
        slide(new, to: 0, remove: false)
    }

    private func slide(_ view: NSView, to x: CGFloat, remove: Bool) {
        let point = NSPoint(x: x, y: 0)
        if reduceMotion {
            view.setFrameOrigin(point)
            if remove { view.removeFromSuperview() }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().setFrameOrigin(point)
        } completionHandler: {
            if remove { view.removeFromSuperview() }
        }
    }
}
