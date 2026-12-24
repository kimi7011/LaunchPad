import AppKit
import Carbon

@main @MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let updates = Updates()
    private let integration = Integration()
    private let trackpad = Trackpad()
    private var suspended = false
    private var retryTrackpad: DispatchWorkItem?
    private let launcher = Launcher(store: LayoutStore())
    private lazy var panel = LauncherPanel(launcher: launcher)
    private var showing = false
    private var previewing = false
    private var previewTimer: Timer?
    private var transition = 0
    private var scanning = false
    private var scanAgain = false

    static func main() {
        let app = NSApplication.shared
        let delegate = Application()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem)) != nil
        panel.delegate = self
        integration.launcher = launcher
        launcher.onCheck = { [weak self] in self?.updates.checkNow() }
        trackpad.onProgress = { [weak self] value in self?.trackProgress(value) }
        launcher.onDismiss = { [weak self] in self?.dismiss() }
        launcher.onSettings = { [weak self] in self?.settings() }
        launcher.onRefresh = { [weak self] in self?.refresh() }
        integration.onReset = { [weak self] in self?.launcher.reset() }
        integration.onPinchChange = { [weak self] enabled in
            guard let self else { return false }
            self.cancelPreview()
            self.retryTrackpad?.cancel()
            if enabled && !self.suspended { return self.connectTrackpad() }
            self.trackpad.stop()
            return !enabled
        }
        trackpad.onGesture = { [weak self] action in
            guard let self, !self.suspended, !self.launcher.hasModal,
                  self.launcher.dragging == nil, NSApp.modalWindow == nil,
                  !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
            switch action {
            case .open:
                if !self.showing {
                    self.panel.suppressMagnificationUntil = ProcessInfo.processInfo.systemUptime + 0.55
                    self.show()
                }
            case .close:
                if self.launcher.inFolder { self.launcher.dismissFolder() }
                else if self.showing { self.dismiss() }
                else { self.cancelPreview() }
            }
        }
        integration.onAppearanceChange = { [weak self] in
            guard let self, self.showing else { return }
            self.show()
        }
        updates.beforePrompt = { [weak self] in self?.dismiss(animated: false) }
        integration.updates = updates
        updates.start()
        setupMenu()
        integration.start(toggle: { [weak self] in self?.toggle() }, settings: { [weak self] in self?.settings() })
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(spaceChanged),
                              name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        for event in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(suspend), name: event, object: nil)
        }
        for event in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(resume), name: event, object: nil)
        }
        if integration.pinchEnabled { integration.setPinchAvailable(connectTrackpad()) }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refreshIcons), name: .NSCalendarDayChanged, object: nil)
        center.addObserver(self, selector: #selector(refreshIcons), name: NSColor.systemColorsDidChangeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(refreshIcons),
            name: .init("AppleInterfaceThemeChangedNotification"), object: nil)
        if atLogin { refresh() } else { show() }
    }

    @objc private func refreshIcons() {
        launcher.icons.invalidate()
        launcher.icons.refreshIfNeeded()
        launcher.refreshOrder()
        if showing && launcher.dragging == nil { launcher.render() }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { launcher.dockMenu() }

    private func setupMenu() {
        let bar = NSMenu()
        let main = NSMenu()
        let item = NSMenuItem()
        item.submenu = main
        bar.addItem(item)
        main.addItem(withTitle: tr("關於 LaunchPad", "About LaunchPad"),
                     action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        main.addItem(withTitle: tr("檢查更新…", "Check for Updates…"), action: #selector(Updates.checkNow), keyEquivalent: "").target = updates
        main.addItem(.separator())
        main.addItem(withTitle: tr("顯示或隱藏 LaunchPad", "Show or Hide LaunchPad"),
                     action: #selector(toggle), keyEquivalent: "l").target = self
        main.addItem(withTitle: tr("設定…", "Settings…"), action: #selector(settings), keyEquivalent: ",").target = self
        main.addItem(.separator())
        main.addItem(withTitle: tr("結束 LaunchPad", "Quit LaunchPad"), action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: tr("編輯", "Edit"))
        let editItem = NSMenuItem()
        editItem.submenu = edit
        bar.addItem(editItem)
        edit.addItem(withTitle: tr("剪下", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: tr("拷貝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: tr("貼上", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: tr("全選", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = bar
    }

    @objc private func settings() {
        dismiss(animated: false)
        integration.showSettings()
    }

    @objc private func spaceChanged() { dismiss(animated: false) }

    @objc private func suspend() {
        suspended = true
        retryTrackpad?.cancel()
        trackpad.stop()
        dismiss(animated: false)
    }

    @objc private func resume() {
        suspended = false
        refreshTrackpad()
    }

    // Bluetooth trackpads can connect a few seconds after the login item runs.
    private func connectTrackpad(attempt: Int = 0) -> Bool {
        if trackpad.start(fingers: integration.fingers) { return true }
        if attempt < 3 { refreshTrackpad(after: Double(2 << attempt), attempt: attempt + 1) }
        return false
    }

    private func refreshTrackpad(after delay: TimeInterval = 0.8, attempt: Int = 0) {
        retryTrackpad?.cancel()
        guard !suspended, integration.pinchEnabled else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.suspended, self.integration.pinchEnabled else { return }
            self.integration.setPinchAvailable(self.connectTrackpad(attempt: attempt))
        }
        retryTrackpad = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    func applicationWillTerminate(_ notification: Notification) {
        retryTrackpad?.cancel()
        trackpad.stop()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        refreshTrackpad()
        if showing { show() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !launcher.hasModal else { return false }
        toggle()
        return false
    }

    @objc private func toggle() { if showing { dismiss() } else { show() } }

    private func refresh() {
        if scanning { scanAgain = true; return }
        scanning = true
        let folders = UserDefaults.standard.stringArray(forKey: "folders") ?? []
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let apps = AppCatalog.scan(extraFolders: folders)
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                self.launcher.updateApps(apps)
                if self.scanAgain {
                    self.scanAgain = false
                    self.refresh()
                }
            }
        }
    }

    private func configurePanel() -> Bool {
        let screens = NSScreen.screens
        let preferred: NSScreen?
        switch UserDefaults.standard.integer(forKey: "screen") {
        case 1: preferred = screens.first
        case 2: preferred = NSScreen.main
        default: preferred = screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        }
        guard let screen = preferred ?? NSScreen.main ?? screens.first else { return false }
        let safe = screen.visibleFrame
        var rect = screen.frame
        if launcher.compactWindow {
            let width = min(890, safe.width - 24), height = min(590, safe.height - 24)
            rect = NSRect(x: safe.midX - width/2, y: safe.midY - height/2, width: width, height: height).integral
        }
        panel.hasShadow = launcher.compactWindow
        panel.level = .init(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + (launcher.includeDock ? 1 : -1))
        panel.setFrame(rect, display: false)
        launcher.prepare(for: screen, columns: integration.columns, rows: integration.rows)
        return true
    }

    private func trackProgress(_ progress: Float) {
        guard !suspended, !reduceMotion, !launcher.hasModal, !launcher.inFolder, launcher.dragging == nil,
              launcher.backgroundDrag == nil, NSApp.modalWindow == nil,
              !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        guard (progress > 0 && !showing) || (progress < 0 && showing) else { cancelPreview(); return }
        if !showing && !previewing {
            guard !panel.isVisible, configurePanel() else { return }
            previewing = true
            panel.ignoresMouseEvents = true
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        previewTimer?.invalidate()
        previewTimer = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelPreview() }
        }
        let fraction = min(0.95, abs(CGFloat(progress)))
        panel.alphaValue = showing ? 1 - 0.75 * fraction : fraction
        let scale = 1 + (1 - panel.alphaValue) * 0.12
        let center = launcher.stage.bounds
        let t = CATransform3DMakeTranslation(center.midX, center.midY, 0)
        launcher.stage.layer?.transform = CATransform3DTranslate(CATransform3DScale(t, scale, scale, 1), -center.midX, -center.midY, 0)
    }

    private func cancelPreview() {
        previewTimer?.invalidate()
        previewTimer = nil
        launcher.stage.layer?.transform = CATransform3DIdentity
        if previewing {
            panel.orderOut(nil)
            panel.ignoresMouseEvents = false
            previewing = false
        }
        if showing { panel.alphaValue = 1 }
    }

    private func show() {
        let wasPreview = previewing
        if !wasPreview && !configurePanel() { return }
        transition += 1
        showing = true
        previewing = false
        previewTimer?.invalidate()
        previewTimer = nil
        launcher.stage.layer?.transform = CATransform3DIdentity
        panel.ignoresMouseEvents = false
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if !wasPreview { panel.alphaValue = reduceMotion ? 1 : 0 }
        panel.makeKeyAndOrderFront(nil)
        launcher.ready(animate: !wasPreview)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0 : 0.14
            panel.animator().alphaValue = 1
        }
        refresh()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !launcher.hasModal, showing else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.panel.isKeyWindow, !self.launcher.hasModal else { return }
            self.dismiss()
        }
    }

    private func dismiss(animated: Bool = true) {
        if previewing { cancelPreview() }
        guard showing else { return }
        previewTimer?.invalidate()
        previewTimer = nil
        launcher.stage.layer?.transform = CATransform3DIdentity
        showing = false
        transition += 1
        let token = transition
        let finish = { [weak self] in
            guard let self, token == self.transition else { return }
            self.panel.orderOut(nil)
            self.launcher.finish()
            if NSApp.isActive, !self.integration.hasVisibleSettings, animated {
                NSApp.hide(nil)
            }
        }
        if !animated || reduceMotion { finish(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.11
            panel.animator().alphaValue = 0
        } completionHandler: { finish() }
    }
}
