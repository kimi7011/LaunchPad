import AppKit
import Carbon.HIToolbox

/// Exercise real AppKit controls with a private layout file and a hidden window.
/// Pass --preview to render local previews. They include the local app names and wallpaper.
@main @MainActor
struct LauncherTests {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let layout = dir.appendingPathComponent("test.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LayoutStore(fileURL: layout)
        let suite = "LaunchPad.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let launcher = Launcher(store: store, defaults: defaults)
        let window = LauncherPanel(launcher: launcher)
        guard let screen = NSScreen.main else { fatalError("An active desktop is required.") }
        let preview = CommandLine.arguments.contains("--preview")
        let records = AppCatalog.scan()
        window.setFrame(screen.frame, display: true)
        launcher.prepare(for: screen, columns: 7, rows: 5)
        launcher.updateApps(records)
        launcher.ready()
        func settle(_ t: Double = 0.52) {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: t))
            window.displayIfNeeded()
        }
        func render(_ name: String) throws {
            if !preview { return }
            let rect = launcher.bounds
            let rep = launcher.bitmapImageRepForCachingDisplay(in: rect)!
            launcher.cacheDisplay(in: rect, to: rep)
            let data = rep.representation(using: .png, properties: [:])!
            try data.write(to: URL(fileURLWithPath: "build/\(name).png"))
        }
        func key(_ code: Int, cmd: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: cmd ? .command : [],
                                         timestamp: 1, windowNumber: window.windowNumber, context: nil,
                                         characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
            window.sendEvent(event)
        }
        func point(_ cell: TileView) -> NSPoint {
            cell.convert(NSPoint(x: cell.iconRect.midX, y: cell.iconRect.midY), to: nil)
        }
        func swipe(_ distance: Int32, cancel: Bool = false) {
            // Local AppKit dispatch only. No synthetic events are posted to the OS.
            for phase in [1, 2, cancel ? 8 : 4] {
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                    wheel1: 0, wheel2: phase == 2 ? distance : 0, wheel3: 0)!
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
                window.sendEvent(NSEvent(cgEvent: event)!)
            }
            settle()
        }
        func mouse(_ type: NSEvent.EventType, _ p: NSPoint, command: Bool = false) {
            let event = NSEvent.mouseEvent(with: type, location: p, modifierFlags: command ? .command : [], timestamp: 1,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: 1)!
            // Hidden windows ignore mouse-down in NSWindow.sendEvent. Use the actual responder hit test.
            if type == .leftMouseDown { launcher.hitTest(p)?.mouseDown(with: event) }
            else { window.sendEvent(event) }
        }
        func drag(_ source: NSPoint, _ end: NSPoint) {
            mouse(.leftMouseDown, source)
            precondition(launcher.dragging != nil, "hit \(String(describing: launcher.hitTest(source))) at \(source), isKey=\(window.isKeyWindow), isVisible=\(window.isVisible)")
            mouse(.leftMouseDragged, end)
            precondition(launcher.dragging?.ghost != nil)
            mouse(.leftMouseUp, end)
            precondition(launcher.dragging == nil)
        }
        settle(0.6)
        precondition(launcher.cells.count == 35 && launcher.pages >= 2)
        precondition(launcher.cells.allSatisfy { !$0.images.isEmpty })
        try render("home")
        key(kVK_RightArrow, cmd: true)
        settle()
        precondition(launcher.homePage == 1 && launcher.home.subviews.count == 1, "page=\(launcher.homePage) grids=\(launcher.home.subviews.count)")
        try render("second")
        key(kVK_LeftArrow, cmd: true)
        settle()
        precondition(launcher.homePage == 0)
        swipe(-170, cancel: true)
        precondition(launcher.homePage == 0 && launcher.home.subviews.count == 1)
        swipe(-170)
        precondition(launcher.homePage == 1 && launcher.home.subviews.count == 1)
        swipe(160)
        precondition(launcher.homePage == 0 && launcher.home.subviews.count == 1)
        key(kVK_RightArrow)
        key(kVK_DownArrow)
        precondition(launcher.selection == 7)
        launcher.search.field.stringValue = "Calculator"
        launcher.search.update()
        launcher.filter()
        precondition(launcher.tiles.first?.id.lowercased() == "com.apple.calculator")
        try render("search")
        launcher.search.field.stringValue = "計算機"
        launcher.filter()
        precondition(launcher.tiles.first?.id.lowercased() == "com.apple.calculator")
        key(kVK_Escape)
        precondition(launcher.results == nil && launcher.cells.count == 35)
        let items = launcher.tiles
        let first = items[0].id
        let second = items[1].id
        drag(point(launcher.cells[0]), point(launcher.cells[1]))
        precondition(launcher.inFolder && launcher.tiles.map(\.id) == [second, first])
        launcher.folderTitle.stringValue = "測試"
        launcher.dismissFolder()
        precondition(launcher.tiles.first?.title == "測試")
        let folderPoint = point(launcher.cells[0])
        mouse(.leftMouseDown, folderPoint)
        mouse(.leftMouseUp, folderPoint)
        precondition(launcher.inFolder)
        settle()
        try render("folder")
        let destination = launcher.convert(NSPoint(x: launcher.homeMetrics.area.minX, y: launcher.home.frame.minY), to: nil)
        drag(point(launcher.cells[1]), destination)
        precondition(!launcher.inFolder && launcher.tiles == items)
        let original = launcher.cells[0]
        let neighbor = launcher.cells[2]
        drag(point(original), neighbor.convert(NSPoint(x: neighbor.bounds.width - 5, y: neighbor.bounds.midY), to: nil))
        precondition(launcher.tiles[2].id == first)
        let copy = LayoutStore(fileURL: layout)
        copy.reconcile(records)
        precondition(copy.tiles == launcher.tiles)
        launcher.reset()
        for (c, r) in [(5, 4), (7, 5), (9, 7)] {
            launcher.prepare(for: screen, columns: c, rows: r)
            precondition(launcher.cells.count == min(c*r, launcher.tiles.count))
            precondition(launcher.home.frame.minY > launcher.search.frame.maxY)
            precondition(launcher.home.frame.maxY < launcher.homeDots.frame.minY)
        }
        launcher.prepare(for: screen, columns: 7, rows: 5)
        let firstPage = launcher.tiles
        for index in [0, 2] {
            let location = point(launcher.cells[index])
            mouse(.leftMouseDown, location, command: true)
            mouse(.leftMouseUp, location, command: true)
        }
        precondition(launcher.marked == [firstPage[0].id, firstPage[2].id])
        drag(point(launcher.cells[0]), point(launcher.cells[3]))
        precondition(launcher.inFolder && launcher.tiles.count == 3)
        let groupID = launcher.folderID!
        launcher.dismissFolder()
        let position = launcher.tiles.firstIndex { $0.id == groupID }!
        launcher.selection = position
        key(kVK_Return)
        precondition(launcher.inFolder && launcher.selection == 0)
        key(kVK_Escape)
        precondition(!launcher.inFolder)
        launcher.reset()
        let upper = launcher.convert(NSPoint(x: 24, y: launcher.home.frame.minY + 1), to: nil)
        let lower = launcher.cells[1].convert(NSPoint(x: launcher.cells[1].bounds.maxX - 1, y: launcher.cells[1].bounds.midY), to: nil)
        mouse(.leftMouseDown, upper, command: true)
        mouse(.leftMouseDragged, lower, command: true)
        mouse(.leftMouseUp, lower, command: true)
        precondition(launcher.marked.count == 2)
        key(kVK_Escape)
        precondition(launcher.marked.isEmpty)
        let startPan = launcher.convert(NSPoint(x: launcher.bounds.midX, y: launcher.home.frame.minY + 2), to: nil)
        let endPan = NSPoint(x: startPan.x - 190, y: startPan.y)
        mouse(.leftMouseDown, startPan)
        mouse(.leftMouseDragged, endPan)
        mouse(.leftMouseUp, endPan)
        settle(0.27)
        precondition(launcher.page == 1)
        launcher.go(to: launcher.pages - 1)
        settle(0.25)
        let addedPage = launcher.pages
        let source = launcher.cells.first!
        let edge = launcher.convert(NSPoint(x: launcher.bounds.maxX - 4, y: launcher.home.frame.midY), to: nil)
        mouse(.leftMouseDown, point(source))
        mouse(.leftMouseDragged, edge)
        settle(0.9)
        precondition(launcher.page == addedPage)
        let firstSlot = launcher.home.convert(NSPoint(x: launcher.metrics.cell(0).midX, y: launcher.metrics.cell(0).midY), to: nil)
        mouse(.leftMouseDragged, firstSlot)
        mouse(.leftMouseUp, firstSlot)
        precondition(launcher.tiles[addedPage * 35].id == source.tile.id)
        precondition(launcher.cells.count == 1)
        launcher.reset()
        let saved = store.tiles
        for mode in AppOrder.allCases {
            launcher.changeOrder(mode)
            precondition(launcher.tiles.count == saved.count && Set(launcher.tiles.map(\.id)) == Set(saved.map(\.id)))
            precondition(store.tiles == saved)
        }
        launcher.changeOrder(.manual)
        store.alias(first, name: "小工具")
        launcher.search.field.stringValue = "xgj"
        launcher.filter()
        precondition(launcher.tiles.contains { $0.id == first })
        store.setHidden([first], true)
        launcher.reloadLibrary()
        precondition(!launcher.tiles.contains { $0.id == first })
        launcher.search.reset()
        precondition(!launcher.dockMenu().items.contains { $0.title == "小工具" })
        store.setHidden([first], false)
        launcher.reloadLibrary()
        precondition(launcher.dockMenu().items.contains { $0.title == "小工具" })
        precondition(!launcher.canTrash(launcher.apps[first]!))
        defaults.set(true, forKey: "vertical")
        defaults.set(true, forKey: "compactWindow")
        defaults.set(true, forKey: "hideFolderLabels")
        window.setFrame(NSRect(x: 50, y: 50, width: 860, height: 575), display: false)
        launcher.prepare(for: screen, columns: 7, rows: 5)
        settle()
        precondition(launcher.cells.count == launcher.tiles.count && launcher.homeDots.isHidden)
        precondition(launcher.cells.first(where: { $0.tile.isFolder })?.showsLabel == false)
        try render("compact")
        key(kVK_RightArrow)
        for _ in 0..<7 { key(kVK_DownArrow) }
        precondition(launcher.selection == 49 && launcher.stream.documentVisibleRect.minY > 0)
        let offset = launcher.stream.documentVisibleRect.minY
        launcher.finish()
        launcher.prepare(for: screen, columns: 7, rows: 5)
        precondition(abs(launcher.stream.documentVisibleRect.minY - offset) < 1.0)
        defaults.set(1, forKey: "returnMode")
        defaults.set(true, forKey: "glass")
        launcher.prepare(for: screen, columns: 9, rows: 7)
        settle()
        precondition(launcher.stream.documentVisibleRect.minY == 0)
        precondition(!launcher.glass.isHidden && launcher.wallpaper.isHidden)
        try render("glass")
        launcher.finish()

        let integration = Integration(defaults: defaults)
        precondition(integration.fingers == [4, 5] && !integration.pinchEnabled)
        for (mode, expected) in [(1, Set([3])), (2, Set([5])), (3, Set([4])), (0, Set([4, 5]))] {
            defaults.set(mode, forKey: "fingers")
            precondition(integration.fingers == expected)
        }
        integration.launcher = launcher
        let settings = integration.makePanel()
        let view = settings.contentView!
        let tabs = view.subviews.compactMap { $0 as? NSSegmentedControl }.first!
        for index in 0..<tabs.segmentCount {
            tabs.selectedSegment = index
            _ = tabs.sendAction(tabs.action, to: tabs.target)
            view.layoutSubtreeIfNeeded()
            let active = view.subviews.compactMap { $0 as? NSStackView }.filter { !$0.isHidden }
            precondition(active.count == 1)
            let frame = active[0].frame
            precondition(frame.minY >= 0 && frame.maxY <= view.bounds.maxY && frame.maxX <= view.bounds.maxX + 1, "Tab \(index) \(frame) outside \(view.bounds)")
            if preview {
                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/settings-\(index).png"))
            }
        }
        print("Launcher tests passed.")
    }
}
