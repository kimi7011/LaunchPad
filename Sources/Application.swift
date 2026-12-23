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
        launcher.onDismiss = { [weak self] in self?.dismiss() }
        launcher.onSettings = { [weak self] in self?.settings() }
        launcher.onRefresh = { [weak self] in self?.refresh() }
        integration.onReset = { [weak self] in self?.launcher.reset() }
        integration.onPinchChange = { [weak self] enabled in
            guard let self else { return false }
            if enabled && !self.suspended { return self.trackpad.start() }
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
                if self.showing { self.dismiss() }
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
        if integration.pinchEnabled { integration.setPinchAvailable(trackpad.start()) }
        if atLogin { refresh() } else { show() }
    }

    private func setupMenu() {
        let bar = NSMenu()
        let main = NSMenu()
        let item = NSMenuItem()
        item.submenu = main
        bar.addItem(item)
        main.addItem(withTitle: tr("關於 LunchPad", "About LunchPad"),
                     action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        main.addItem(withTitle: tr("檢查更新…", "Check for Updates…"), action: #selector(Updates.checkNow), keyEquivalent: "").target = updates
        main.addItem(.separator())
        main.addItem(withTitle: tr("顯示或隱藏 LunchPad", "Show or Hide LunchPad"),
                     action: #selector(toggle), keyEquivalent: "l").target = self
        main.addItem(withTitle: tr("設定…", "Settings…"), action: #selector(settings), keyEquivalent: ",").target = self
        main.addItem(.separator())
        main.addItem(withTitle: tr("結束 LunchPad", "Quit LunchPad"), action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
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

    private func refreshTrackpad() {
        retryTrackpad?.cancel()
        guard !suspended, integration.pinchEnabled else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.suspended, self.integration.pinchEnabled else { return }
            self.integration.setPinchAvailable(self.trackpad.start())
        }
        retryTrackpad = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: task)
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
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let apps = AppCatalog.scan()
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

    private func show() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        transition += 1
        showing = true
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        panel.setFrame(screen.frame, display: false)
        launcher.prepare(for: screen, columns: integration.columns, rows: integration.rows)
        panel.alphaValue = reduceMotion ? 1 : 0
        panel.makeKeyAndOrderFront(nil)
        launcher.ready()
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
        guard showing else { return }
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
