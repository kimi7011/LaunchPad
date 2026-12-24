import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// The shortcut belongs to the running app. Never rewrite the user's system shortcuts.
@MainActor
private final class GlobalShortcut {
    struct Choice {
        let title: String
        let key: Int
        let modifiers: Int

        var isSystemShortcut: Bool {
            var list: Unmanaged<CFArray>?
            guard CopySymbolicHotKeys(&list) == noErr,
                  let entries = list?.takeRetainedValue() as? [[String: Any]] else { return false }
            return entries.contains {
                $0[kHISymbolicHotKeyEnabled] as? Bool == true &&
                $0[kHISymbolicHotKeyCode] as? Int == key &&
                $0[kHISymbolicHotKeyModifiers] as? Int == modifiers
            }
        }
    }

    var choices = [
        Choice(title: tr("⌥ 空白鍵", "⌥ Space"), key: kVK_Space, modifiers: optionKey),
        Choice(title: "F4", key: kVK_F4, modifiers: 0),
        Choice(title: tr("⌃⌥ 空白鍵", "⌃⌥ Space"), key: kVK_Space, modifiers: controlKey | optionKey),
        Choice(title: "⌃⌥ L", key: kVK_ANSI_L, modifiers: controlKey | optionKey),
        Choice(title: "⌥⌘ L", key: kVK_ANSI_L, modifiers: optionKey | cmdKey),
        Choice(title: tr("自訂…", "Custom…"), key: -1, modifiers: 0)
    ]
    var action: (() -> Void)?
    private(set) var active: Int?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var held = false

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }

    private func installHandler() -> Bool {
        if handler != nil { return true }
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x4C504144 else { return OSStatus(eventNotHandledErr) } // LPAD
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let index = Int(id.id)
            // Application target events run on AppKit's main event loop.
            MainActor.assumeIsolated {
                guard shortcut.active == index else { return }
                let fire = down && !shortcut.held
                shortcut.held = down
                if fire { shortcut.action?() }
            }
            return noErr
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        return result == noErr
    }

    /// Reserve a replacement before releasing the working shortcut.
    func select(_ index: Int) -> Bool {
        if active == index { return true }
        var replacement: EventHotKeyRef?
        if choices.indices.contains(index) {
            let choice = choices[index]
            guard (0...127).contains(choice.key), !choice.isSystemShortcut, installHandler() else { return false }
            let id = EventHotKeyID(signature: 0x4C504144, id: UInt32(index))
            guard RegisterEventHotKey(UInt32(choice.key), UInt32(choice.modifiers), id,
                                      GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive),
                                      &replacement) == noErr else { return false }
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = replacement
        active = replacement == nil ? nil : index
        held = false
        return true
    }
}

@MainActor
final class Integration: NSObject, NSWindowDelegate {
    weak var launcher: Launcher?
    var fingers: Set<Int> {
        switch defaults.integer(forKey: "fingers") {
        case 1: return [3]
        case 2: return [5]
        case 3: return [4]
        default: return [4, 5]
        }
    }
    var onReset: (() -> Void)?
    var onAppearanceChange: (() -> Void)?
    weak var updates: Updates?
    @objc private func toggleChecks(_ sender: NSMenuItem) {
        defaults.set(sender.state == .on, forKey: "disableUpdateChecks")
        updateMenu()
    }
    var onPinchChange: ((Bool) -> Bool)?
    var pinchEnabled: Bool { startup.pinchEnabled }
    var columns: Int { preference("columns", in: 5...9, fallback: 7) }
    var rows: Int { preference("rows", in: 4...7, fallback: 5) }
    var showMenuBarIcon: Bool { !defaults.bool(forKey: "hideMenuBarIcon") }
    var hasVisibleSettings: Bool { panel?.isVisible == true }

    let defaults: UserDefaults
    let startup: Startup
    private var loginError: String?
    private let loginHint = NSTextField(labelWithString: "")

    init(defaults: UserDefaults = .standard, loginService: LoginItemService = SMAppService.mainApp) {
        self.defaults = defaults
        self.startup = Startup(defaults: defaults, service: loginService)
        super.init()
    }
    private var statusMenu: NSMenu?
    private var sections: [NSStackView] = []
    private var preferences = [NSControl]()
    private let delayField = NSTextField()
    private let hiddenButton = NSButton()
    private let foldersButton = NSButton()
    private let defaultIcon = NSApp.applicationIconImage
    private var customIndex: Int { shortcut.choices.count - 1 }
    private let shortcut = GlobalShortcut()
    private var toggle: (() -> Void)?
    private var settings: (() -> Void)?
    private var statusItem: NSStatusItem?
    private var panel: NSWindow?
    private var cornerTimer: Timer?
    private var cornerArmed = false
    private var cornerEntered = false
    private let shortcutPicker = NSPopUpButton()
    private let cornerPicker = NSPopUpButton()
    private let columnsPicker = NSPopUpButton()
    private let rowsPicker = NSPopUpButton()
    private let pinchSwitch = NSSwitch()
    private let pinchStatus = NSTextField(labelWithString: "")
    private var pinchAvailable = false
    private lazy var retryButton = NSButton(title: tr("重試", "Retry"), target: self, action: #selector(retryPinch))
    private let pinchInstructions = tr("向內捏合以開啟 LaunchPad，向外張開以關閉。",
                                       "Pinch to open. Spread to close.")
    private let pinchPrivacy = tr("使用 macOS 非公開介面，觸控資料只在這台 Mac 上處理。",
                                  "Uses a nonpublic macOS interface. Touch data stays on this Mac.")
    private let loginSwitch = NSSwitch()
    private let dockSwitch = NSSwitch()
    private let menuSwitch = NSSwitch()
    private let shortcutHint = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private var shortcutConflict = false

    private enum Corner: Int, CaseIterable {
        case off, topLeft, topRight, bottomLeft, bottomRight

        var title: String {
            switch self {
            case .off: return tr("關閉", "Off")
            case .topLeft: return tr("左上角", "Top Left")
            case .topRight: return tr("右上角", "Top Right")
            case .bottomLeft: return tr("左下角", "Bottom Left")
            case .bottomRight: return tr("右下角", "Bottom Right")
            }
        }
    }

    private var corner: Corner { Corner(rawValue: defaults.integer(forKey: "hotCorner")) ?? .off }
    private var shortcutIndex: Int {
        preference("shortcut", in: 0...shortcut.choices.count, fallback: 0)
    }
    private var showDock: Bool { !defaults.bool(forKey: "hideDockIcon") }

    private func preference(_ key: String, in range: ClosedRange<Int>, fallback: Int) -> Int {
        let value = defaults.integer(forKey: key)
        return range.contains(value) ? value : fallback
    }

    func start(toggle: @escaping () -> Void, settings: @escaping () -> Void) {
        self.toggle = toggle
        self.settings = settings
        do {
            try startup.prepare(appURL: Bundle.main.bundleURL, hasExistingLayout: launcher?.store.snapshot.tiles.isEmpty == false)
        } catch {
            loginError = error.localizedDescription
            NSLog("LaunchPad login item registration failed: %@", error.localizedDescription)
        }
        if let key = defaults.object(forKey: "shortcutKey") as? Int, (0...127).contains(key),
           let name = defaults.string(forKey: "shortcutTitle") {
            shortcut.choices[customIndex] = .init(title: name, key: key, modifiers: defaults.integer(forKey: "shortcutModifiers"))
        }
        applyIcon()
        shortcut.action = { [weak self] in self?.toggleLauncher() }
        shortcutConflict = !shortcut.select(shortcutIndex)
        let policy: NSApplication.ActivationPolicy = showDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
        updateMenu()
        updateCorner()
    }

    @objc private func toggleLauncher() {
        guard panel?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        toggle?()
    }

    @objc private func openSettings() { settings?() }
    @objc private func quit() { NSApp.terminate(nil) }

    private func updateMenu() {
        guard showMenuBarIcon else {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                NSColor.black.setStroke()
                for y in 0..<3 {
                    for x in 0..<3 {
                        let rect = NSRect(x: 1.5 + CGFloat(x) * 6, y: 1.5 + CGFloat(y) * 6, width: 3, height: 3)
                        let path = NSBezierPath(roundedRect: rect, xRadius: 0.9, yRadius: 0.9)
                        path.lineWidth = 1.1
                        path.stroke()
                    }
                }
                return true
            }
            icon.isTemplate = true
            icon.accessibilityDescription = "LaunchPad"
            item.button?.image = icon
            item.button?.toolTip = tr("LaunchPad · 右鍵開啟選單", "LaunchPad · Right-click for options")
            item.button?.target = self
            item.button?.action = #selector(statusClicked(_:))
            item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
            statusItem = item
        }
        let menu = NSMenu()
        var label = tr("顯示或隱藏 LaunchPad", "Show or Hide LaunchPad")
        if let active = shortcut.active { label += "    " + shortcut.choices[active].title }
        menu.addItem(withTitle: label, action: #selector(toggleLauncher), keyEquivalent: "").target = self
        if shortcutConflict {
            menu.addItem(withTitle: tr("快速鍵無法使用", "Shortcut unavailable"), action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        let pinch = menu.addItem(withTitle: tr("觸控板捏合手勢", "Trackpad Pinch"),
                                 action: #selector(changePinch(_:)), keyEquivalent: "")
        pinch.target = self
        pinch.state = pinchEnabled ? .on : .off
        pinch.toolTip = pinchInstructions + "\n" + pinchPrivacy
        if #available(macOS 14.4, *) {
            pinch.subtitle = tr("非公開介面，僅在本機處理", "Nonpublic API · On-device processing")
        }
        if pinchEnabled && !pinchAvailable {
            menu.addItem(withTitle: tr("重新偵測觸控式軌跡板", "Retry Trackpad Detection"),
                         action: #selector(retryPinch), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: tr("檢查更新…", "Check for Updates…"), action: #selector(Updates.checkNow), keyEquivalent: "").target = updates
        let automatic = menu.addItem(withTitle: tr("自動檢查更新", "Automatically Check for Updates"), action: #selector(toggleChecks(_:)), keyEquivalent: "")
        automatic.target = self
        automatic.state = defaults.bool(forKey: "disableUpdateChecks") ? .off : .on
        menu.addItem(withTitle: tr("設定…", "Settings…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: tr("結束 LaunchPad", "Quit LaunchPad"), action: #selector(quit), keyEquivalent: "q").target = self
        statusMenu = menu
    }

    @objc private func statusClicked(_ button: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseDown || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            statusMenu?.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        } else { toggleLauncher() }
    }

    // Check only the current pointer location while explicitly enabled. No event taps.
    private func updateCorner() {
        cornerTimer?.invalidate()
        cornerTimer = nil
        cornerArmed = false
        cornerEntered = false
        let selected = corner
        guard selected != .off else { return }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.checkCorner(selected)
            }
        }
        timer.tolerance = 0.025
        RunLoop.main.add(timer, forMode: .common)
        cornerTimer = timer
    }

    private func checkCorner(_ selected: Corner) {
        let pointer = NSEvent.mouseLocation
        let left = selected == .topLeft || selected == .bottomLeft
        let top = selected == .topLeft || selected == .topRight
        let distance = NSScreen.screens.map { screen in
            let rect = screen.frame
            return max(abs(pointer.x - (left ? rect.minX : rect.maxX)),
                       abs(pointer.y - (top ? rect.maxY : rect.minY)))
        }.min() ?? .infinity

        if distance > 12 { cornerArmed = true }
        defer { cornerEntered = distance <= 2 }
        guard cornerArmed, distance <= 2 else { return }
        if NSEvent.pressedMouseButtons != 0 {
            cornerArmed = false
        } else if cornerEntered {
            cornerArmed = false
            toggleLauncher()
        }
    }

    func showSettings() {
        if panel == nil { panel = makePanel() }
        refreshPanel()
        NSApp.activate()
        panel?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshPanel() }

    // The user's choice outlives a disconnected device. Recheck on wake or when explicitly requested.
    func setPinchAvailable(_ available: Bool) {
        pinchAvailable = available
        if toggle != nil { updateMenu() }
        if panel != nil { refreshPinchStatus() }
    }

    private func refreshPinchStatus() {
        let unavailable = pinchEnabled && !pinchAvailable
        pinchSwitch.state = pinchEnabled ? .on : .off
        retryButton.isHidden = !unavailable
        pinchStatus.textColor = unavailable ? .systemOrange : .secondaryLabelColor
        if unavailable {
            pinchStatus.stringValue = tr("手勢無法使用", "Gesture unavailable")
        } else if pinchEnabled {
            pinchStatus.stringValue = tr("已連接觸控式軌跡板", "Trackpad connected")
        } else {
            pinchStatus.stringValue = tr("手勢已關閉", "Gesture off")
        }
    }

    @objc private func changePinch(_ sender: Any) {
        let enabled = (sender as? NSSwitch).map { $0.state == .on } ?? !pinchEnabled
        startup.pinchEnabled = enabled
        let available = onPinchChange?(enabled) ?? false
        setPinchAvailable(enabled && available)
    }

    @objc private func retryPinch() {
        guard pinchEnabled else { return }
        setPinchAvailable(onPinchChange?(true) ?? false)
    }

    @objc private func openTrackpadSettings() {
        let workspace = NSWorkspace.shared
        if let url = URL(string: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension"),
           workspace.open(url) { return }
        if let app = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            workspace.openApplication(at: app, configuration: .init())
        }
    }

    func refreshPanel() {
        refreshOptions()
        refreshPinchStatus()
        shortcutPicker.selectItem(at: shortcutIndex)
        cornerPicker.selectItem(at: corner.rawValue)
        columnsPicker.selectItem(at: columns - 5)
        rowsPicker.selectItem(at: rows - 4)
        dockSwitch.state = showDock ? .on : .off
        menuSwitch.state = showMenuBarIcon ? .on : .off
        let status = startup.service.status
        loginSwitch.state = status == .enabled ? .on : .off
        if status == .enabled { loginError = nil }
        if status == .requiresApproval {
            loginHint.stringValue = tr("請在「系統設定 → 一般 → 登入項目與延伸功能」允許 LaunchPad。",
                                       "Allow LaunchPad in System Settings → General → Login Items & Extensions.")
        } else {
            loginHint.stringValue = loginError ?? ""
        }
        loginHint.toolTip = loginHint.stringValue
        loginHint.isHidden = loginHint.stringValue.isEmpty
        countLabel.stringValue = tr("每頁最多 \(columns * rows) 個項目", "Up to \(columns * rows) items per page")
        shortcutHint.textColor = shortcutConflict ? .systemRed : .secondaryLabelColor
        if shortcutConflict {
            shortcutHint.stringValue = tr("此快速鍵無法使用，請選擇其他組合。",
                                         "This shortcut is unavailable. Choose another combination.")
        } else if shortcut.active == 1 {
            shortcutHint.stringValue = tr("部分鍵盤需同時按住 fn 和 F4。", "On some keyboards, hold Fn while pressing F4.")
        } else {
            shortcutHint.stringValue = tr("選擇螢幕角落後，將游標停在該處即可顯示或隱藏 LaunchPad。",
                                         "Choose a screen corner and pause there to show or hide LaunchPad.")
        }
    }

    @objc private func changeShortcut() {
        let index = shortcutPicker.indexOfSelectedItem
        if index == customIndex { recordShortcut(); return }
        if shortcut.select(index) {
            defaults.set(index, forKey: "shortcut")
            shortcutConflict = false
        } else {
            alert(title: tr("無法使用此快速鍵", "Shortcut Unavailable"),
                  message: tr("系統或其他 App 可能已使用此組合。請選擇其他快速鍵。",
                              "macOS or another app may already use this combination. Try another shortcut."))
        }
        updateMenu()
        refreshPanel()
    }

    @objc private func changeCorner() {
        defaults.set(cornerPicker.indexOfSelectedItem, forKey: "hotCorner")
        updateCorner()
    }

    @objc private func changeLogin() {
        let enabled = loginSwitch.state == .on
        loginError = nil
        do {
            try startup.setLoginEnabled(enabled)
        } catch {
            if startup.service.status != .requiresApproval {
                loginError = error.localizedDescription
                alert(title: tr("無法變更登入項目", "Couldn’t Update Login Item"), message: error.localizedDescription)
            }
        }
        if enabled && startup.service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        refreshPanel()
    }

    @objc private func changeDock() {
        let hidden = dockSwitch.state == .off
        if NSApp.setActivationPolicy(hidden ? .accessory : .regular) {
            defaults.set(hidden, forKey: "hideDockIcon")
            DispatchQueue.main.async { [weak self] in
                NSApp.activate()
                self?.panel?.makeKeyAndOrderFront(nil)
            }
        } else {
            refreshPanel()
            alert(title: tr("無法變更 Dock 設定", "Couldn’t Update Dock Icon"),
                  message: tr("請重新啟動 LaunchPad 後再試一次。", "Restart LaunchPad and try again."))
        }
    }

    @objc private func changeMenu() {
        defaults.set(menuSwitch.state == .off, forKey: "hideMenuBarIcon")
        updateMenu()
    }

    @objc private func changeGrid() {
        defaults.set(columnsPicker.indexOfSelectedItem + 5, forKey: "columns")
        defaults.set(rowsPicker.indexOfSelectedItem + 4, forKey: "rows")
        refreshPanel()
        onAppearanceChange?()
    }

    func alert(title: String, message: String) {
        guard let panel else { return }
        let warning = NSAlert()
        warning.messageText = title
        warning.informativeText = message
        warning.beginSheetModal(for: panel)
    }

    @objc private func resetLayout() {
        guard let panel else { return }
        let warning = NSAlert()
        warning.messageText = tr("要重置 LaunchPad 排列嗎？", "Reset LaunchPad Layout?")
        warning.informativeText = tr("這會解散 LaunchPad 檔案夾並恢復預設排列，所有 App 都會保留。",
                                     "This removes LaunchPad folders and restores the default order. All apps are kept.")
        warning.addButton(withTitle: tr("取消", "Cancel")).keyEquivalent = "\r"
        warning.addButton(withTitle: tr("重置排列", "Reset Layout")).hasDestructiveAction = true
        warning.beginSheetModal(for: panel) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.onReset?() }
        }
    }

    private func recordShortcut() {
        let dialog = NSAlert()
        dialog.messageText = tr("按下新的組合鍵", "Press a new shortcut")
        dialog.informativeText = tr("請搭配 ⌘、⌃ 或 ⌥，也可以直接按 F1 至 F20。", "Use ⌘, ⌃ or ⌥, or press F1 through F20.")
        dialog.addButton(withTitle: tr("取消", "Cancel")).keyEquivalent = "\u{1b}"
        var recorded: GlobalShortcut.Choice?
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard event.window === dialog.window, !event.isARepeat, Int(event.keyCode) != kVK_Escape else { return event }
            var flags = 0, title = ""
            for (mask, flag, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
                                          (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")] where event.modifierFlags.contains(mask) {
                flags |= flag
                title += symbol
            }
            let chars = event.charactersIgnoringModifiers ?? ""
            let code = Int(chars.utf16.first ?? 0)
            if (NSF1FunctionKey...NSF20FunctionKey).contains(code) { title += "F" + String(code - NSF1FunctionKey + 1) }
            else {
                guard flags & (controlKey | optionKey | cmdKey) != 0, !chars.isEmpty else { NSSound.beep(); return nil }
                let labels = [kVK_Space: tr("空白鍵", "Space"), kVK_Return: "↩", kVK_Tab: "⇥",
                              kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→"]
                title += labels[Int(event.keyCode)] ?? chars.uppercased()
            }
            recorded = .init(title: title, key: Int(event.keyCode), modifiers: flags)
            NSApp.stopModal(withCode: .OK)
            return nil
        }
        _ = dialog.runModal()
        if let monitor { NSEvent.removeMonitor(monitor) }
        defer { refreshPanel(); updateMenu() }
        guard let choice = recorded else { return }
        let old = shortcut.choices[customIndex]
        let replace = shortcut.active == customIndex
        if replace { _ = shortcut.select(shortcut.choices.count) }
        shortcut.choices[customIndex] = choice
        if shortcut.select(customIndex) {
            defaults.set(choice.key, forKey: "shortcutKey")
            defaults.set(choice.modifiers, forKey: "shortcutModifiers")
            defaults.set(choice.title, forKey: "shortcutTitle")
            defaults.set(customIndex, forKey: "shortcut")
            shortcutPicker.item(at: customIndex)?.title = choice.title + "…"
            shortcutConflict = false
        } else {
            shortcut.choices[customIndex] = old
            if replace { shortcutConflict = !shortcut.select(customIndex) }
            alert(title: tr("無法使用此快速鍵", "Shortcut unavailable"), message: tr("請選擇其他組合。", "Try another combination."))
        }
    }

    private func applyIcon() {
        NSApp.applicationIconImage = defaults.bool(forKey: "rocket") ? AppIcons.rocket() : defaultIcon
    }

    @objc private func changeSection(_ control: NSSegmentedControl) {
        for (i, section) in sections.enumerated() { section.isHidden = i != control.selectedSegment }
    }

    @objc private func optionChanged(_ sender: NSControl) {
        guard let key = sender.identifier?.rawValue else { return }
        if let toggle = sender as? NSSwitch { defaults.set(toggle.state == .on, forKey: key) }
        else if let picker = sender as? NSPopUpButton { defaults.set(picker.indexOfSelectedItem, forKey: key) }
        else { defaults.set(sender.integerValue, forKey: key) }
        switch key {
        case "fingers": if pinchEnabled { retryPinch() }
        case "rocket": applyIcon()
        case "order": launcher?.changeOrder(AppOrder(rawValue: defaults.integer(forKey: key)) ?? .manual)
        case "freePlacement":
            if defaults.bool(forKey: key) { launcher?.changeOrder(.manual) }
        case "delay": defaults.set(min(86400, max(1, delayField.integerValue)), forKey: key)
        default: break
        }
        refreshOptions()
        onAppearanceChange?()
    }

    private func refreshOptions() {
        for control in preferences {
            guard let key = control.identifier?.rawValue else { continue }
            if let toggle = control as? NSSwitch { toggle.state = defaults.bool(forKey: key) ? .on : .off }
            else if let picker = control as? NSPopUpButton { picker.selectItem(at: defaults.integer(forKey: key)) }
            else {
                let fallback = key == "blur" ? 15 : (key == "delay" ? 60 : 50)
                control.integerValue = defaults.object(forKey: key) as? Int ?? fallback
            }
            switch key {
            case "delay": control.isEnabled = defaults.integer(forKey: "returnMode") == 2
            case "blur": control.isEnabled = !defaults.bool(forKey: "glass")
            case "glassStrength": control.isEnabled = defaults.bool(forKey: "glass")
            case "coverDock": control.isEnabled = !defaults.bool(forKey: "compactWindow")
            default: break
            }
        }
        let hidden = launcher?.store.hidden.count ?? 0
        hiddenButton.title = tr("顯示隱藏的 App", "Unhide Apps") + " (\(hidden))"
        hiddenButton.isEnabled = hidden > 0
        let count = defaults.stringArray(forKey: "folders")?.count ?? 0
        foldersButton.title = tr("移除來源", "Remove Source") + " (\(count))"
        foldersButton.isEnabled = count > 0
    }

    func makePanel() -> NSWindow {
        let width: CGFloat = 438
        let tabs = NSSegmentedControl(labels: [tr("啟動", "Activation"), tr("瀏覽", "Navigation"),
            tr("外觀", "Appearance"), tr("管理", "Library")], trackingMode: .selectOne, target: self,
            action: #selector(changeSection(_:)))
        tabs.selectedSegment = 0
        tabs.segmentDistribution = .fillEqually
        tabs.translatesAutoresizingMaskIntoConstraints = false
        sections = (0..<tabs.segmentCount).map { index in
            let section = NSStackView()
            section.orientation = .vertical
            section.alignment = .leading
            section.spacing = 11
            section.translatesAutoresizingMaskIntoConstraints = false
            section.isHidden = index != 0
            return section
        }
        var stack = sections[0]
        func link(_ key: String, to control: NSControl) {
            control.identifier = NSUserInterfaceItemIdentifier(key)
            control.target = self
            control.action = #selector(optionChanged(_:))
            preferences.append(control)
        }
        func option(_ key: String, _ title: String, _ items: [String]) {
            let picker = NSPopUpButton()
            picker.addItems(withTitles: items)
            picker.setAccessibilityLabel(title)
            picker.widthAnchor.constraint(equalToConstant: 192).isActive = true
            link(key, to: picker)
            row(NSTextField(labelWithString: title), picker)
        }
        func toggle(_ key: String, _ title: String) {
            let control = NSSwitch()
            link(key, to: control)
            control.setAccessibilityLabel(title)
            row(NSTextField(labelWithString: title), control)
        }
        func slider(_ key: String, _ title: String, _ maximum: Double) {
            let slider = NSSlider(value: 0, minValue: 0, maxValue: maximum, target: nil, action: nil)
            slider.setAccessibilityLabel(title)
            slider.widthAnchor.constraint(equalToConstant: 190).isActive = true
            link(key, to: slider)
            row(NSTextField(labelWithString: title), slider)
        }
        func button(_ title: String, _ action: Selector) -> NSButton {
            NSButton(title: title, target: self, action: action)
        }
        func row(_ leading: NSView, _ trailing: NSView) {
            let line = NSStackView(views: [leading, NSView(), trailing])
            line.distribution = .fill
            line.alignment = .centerY
            line.widthAnchor.constraint(equalToConstant: width).isActive = true
            stack.addArrangedSubview(line)
        }
        func heading(_ text: String) {
            let label = NSTextField(labelWithString: text)
            label.font = .boldSystemFont(ofSize: 13)
            stack.addArrangedSubview(label)
        }
        func separator() {
            let rule = NSBox()
            rule.boxType = .separator
            rule.widthAnchor.constraint(equalToConstant: width).isActive = true
            stack.addArrangedSubview(rule)
        }
        func configure(_ picker: NSPopUpButton, _ title: String, _ options: [String], _ action: Selector) {
            picker.addItems(withTitles: options)
            picker.target = self
            picker.action = action
            picker.setAccessibilityLabel(title)
        }
        func switchRow(_ title: String, _ control: NSSwitch, _ action: Selector) {
            control.target = self
            control.action = action
            control.setAccessibilityLabel(title)
            row(NSTextField(labelWithString: title), control)
        }
        func note(_ label: NSTextField) {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.widthAnchor.constraint(equalToConstant: width).isActive = true
            stack.addArrangedSubview(label)
        }

        heading(tr("啟動方式", "Activation"))
        let keyTitle = tr("全域快速鍵", "Global shortcut")
        configure(shortcutPicker, keyTitle, shortcut.choices.map(\.title) + [tr("關閉", "Off")], #selector(changeShortcut))
        if shortcut.choices[customIndex].key >= 0 { shortcutPicker.item(at: customIndex)?.title += "…" }
        let cornerTitle = tr("螢幕角落", "Hot corner")
        configure(cornerPicker, cornerTitle, Corner.allCases.map(\.title), #selector(changeCorner))
        for picker in [shortcutPicker, cornerPicker] {
            picker.widthAnchor.constraint(equalToConstant: 148).isActive = true
        }
        row(NSTextField(labelWithString: keyTitle), shortcutPicker)
        row(NSTextField(labelWithString: cornerTitle), cornerPicker)
        note(shortcutHint)
        separator()
        switchRow(tr("觸控板捏合手勢", "Trackpad pinch"), pinchSwitch, #selector(changePinch(_:)))
        option("fingers", tr("手指數量", "Fingers"), [tr("四指或五指", "Four or five"), tr("三指", "Three"),
            tr("五指", "Five"), tr("四指", "Four")])
        let conflicts = tr("若與「App」或「顯示桌面」衝突，請至「系統設定」→「觸控式軌跡板」→「更多手勢」調整。",
                           "If Apps or Show Desktop also activates, adjust the gestures in System Settings → Trackpad → More Gestures.")
        let details = NSTextField(wrappingLabelWithString: [pinchInstructions, pinchPrivacy, conflicts].joined(separator: "\n"))
        details.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        details.textColor = .secondaryLabelColor
        details.preferredMaxLayoutWidth = width
        details.widthAnchor.constraint(equalToConstant: width).isActive = true
        stack.addArrangedSubview(details)
        let trackpad = NSButton(title: tr("觸控式軌跡板設定…", "Trackpad Settings…"), target: self,
                                action: #selector(openTrackpadSettings))
        pinchStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        row(pinchStatus, NSStackView(views: [retryButton, trackpad]))
        separator()
        switchRow(tr("登入時打開 LaunchPad", "Open LaunchPad at login"), loginSwitch, #selector(changeLogin))
        note(loginHint)
        switchRow(tr("在 Dock 顯示", "Show in Dock"), dockSwitch, #selector(changeDock))
        switchRow(tr("在選單列顯示", "Show in menu bar"), menuSwitch, #selector(changeMenu))
        toggle("recentDock", tr("Dock 選單只顯示最近開啟", "Only recent apps in Dock menu"))
        stack = sections[1]
        heading(tr("視窗", "Window"))
        toggle("compactWindow", tr("小視窗模式", "Compact window"))
        toggle("coverDock", tr("全螢幕時遮住 Dock", "Cover Dock in full screen"))
        option("screen", tr("顯示位置", "Display"), [tr("游標所在螢幕", "Pointer"), tr("主螢幕", "Primary"), tr("目前使用的螢幕", "Active")])
        separator()
        heading(tr("導覽", "Browsing"))
        toggle("vertical", tr("垂直捲動", "Vertical scrolling"))
        option("returnMode", tr("再次開啟時", "When reopening"), [tr("保留上次位置", "Resume"), tr("一律回首頁", "Always go home"), tr("延遲後回首頁", "Go home after delay")])
        delayField.alignment = .right
        delayField.widthAnchor.constraint(equalToConstant: 88).isActive = true
        link("delay", to: delayField)
        row(NSTextField(labelWithString: tr("回首頁延遲秒數", "Delay in seconds")), delayField)
        separator()
        heading(tr("排列", "Layout"))
        configure(columnsPicker, tr("欄數", "Columns"), (5...9).map { tr("\($0) 欄", "\($0) columns") }, #selector(changeGrid))
        configure(rowsPicker, tr("列數", "Rows"), (4...7).map { tr("\($0) 列", "\($0) rows") }, #selector(changeGrid))
        let dimensions = NSStackView(views: [columnsPicker, NSTextField(labelWithString: "×"), rowsPicker])
        row(NSTextField(labelWithString: tr("圖像格線", "Icon grid")), dimensions)
        countLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        countLabel.textColor = .secondaryLabelColor
        row(countLabel, NSButton(title: tr("重置排列…", "Reset Layout…"), target: self, action: #selector(resetLayout)))
        toggle("freePlacement", tr("允許留白（自訂排序）", "Allow gaps in custom order"))
        stack = sections[2]
        heading(tr("背景", "Background"))
        toggle("glass", tr("使用玻璃背景", "Use glass instead of wallpaper"))
        slider("blur", tr("桌布模糊", "Wallpaper blur"), 40)
        slider("glassStrength", tr("玻璃強度", "Glass strength"), 100)
        separator()
        heading(tr("圖像與名稱", "Icons and labels"))
        toggle("hideAppLabels", tr("隱藏 App 名稱", "Hide app names"))
        toggle("hideFolderLabels", tr("隱藏檔案夾名稱", "Hide folder names"))
        toggle("rocket", tr("Dock 使用火箭圖像", "Rocket icon in Dock"))
        separator()
        heading(tr("預覽", "Preview"))
        let sample = NSImageView(image: AppIcons.rocket())
        sample.imageScaling = .scaleProportionallyUpOrDown
        sample.widthAnchor.constraint(equalToConstant: 80).isActive = true
        sample.heightAnchor.constraint(equalToConstant: 80).isActive = true
        row(NSTextField(labelWithString: tr("火箭樣式", "Rocket style")), sample)
        stack = sections[3]
        heading(tr("App 管理", "App management"))
        option("order", tr("排序方式", "Sort by"), AppOrder.allCases.map(\.title))
        hiddenButton.target = self
        hiddenButton.action = #selector(unhide(_:))
        hiddenButton.bezelStyle = .rounded
        row(hiddenButton, button(tr("重新排列…", "Rearrange…"), #selector(rearrange(_:))))
        separator()
        heading(tr("額外的 App 來源", "Additional app sources"))
        foldersButton.target = self
        foldersButton.action = #selector(removeFolder(_:))
        foldersButton.bezelStyle = .rounded
        row(button(tr("加入檔案夾…", "Add Folder…"), #selector(addFolder)), foldersButton)
        separator()
        heading(tr("版面備份與移轉", "Backup and migration"))
        row(button(tr("匯入原生 Launchpad…", "Import Apple Launchpad…"), #selector(importNative)),
            button(tr("從檔案匯入…", "Import File…"), #selector(importFile)))
        row(button(tr("打開備份位置", "Show Backups"), #selector(showBackups)),
            button(tr("匯出版面…", "Export Layout…"), #selector(exportFile)))
        note(NSTextField(labelWithString: tr("支援版面 JSON、原生 db 和部分 LaunchNext 資料庫。", "Accepts layout JSON, native db and some LaunchNext stores.")))
        separator()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let name = NSTextField(labelWithString: "LaunchPad " + version)
        name.textColor = .secondaryLabelColor
        let check = NSButton(title: tr("檢查更新…", "Check for Updates…"), target: updates, action: #selector(Updates.checkNow))
        row(name, NSStackView(views: [check, NSButton(title: tr("結束 LaunchPad", "Quit LaunchPad"), target: self, action: #selector(quit))]))

        refreshPanel()
        let height = sections.map { $0.fittingSize.height }.max() ?? 400
        let size = NSSize(width: width + 48, height: max(480, ceil(height)) + 78)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = tr("LaunchPad 設定", "LaunchPad Settings")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        if let view = window.contentView {
            view.addSubview(tabs)
            NSLayoutConstraint.activate([
                tabs.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
                tabs.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
                tabs.topAnchor.constraint(equalTo: view.topAnchor, constant: 14)
            ])
            for section in sections {
                view.addSubview(section)
                NSLayoutConstraint.activate([
                    section.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
                    section.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 18)
                ])
            }
        }
        window.center()
        return window
    }
}
