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
        let launcher = Launcher(store: store)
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
        func mouse(_ type: NSEvent.EventType, _ p: NSPoint) {
            let event = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 1,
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
        launcher.finish()
        print("Launcher tests passed.")
    }
}
