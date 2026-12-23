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

    let choices = [
        Choice(title: tr("⌥ 空白鍵", "⌥ Space"), key: kVK_Space, modifiers: optionKey),
        Choice(title: "F4", key: kVK_F4, modifiers: 0),
        Choice(title: tr("⌃⌥ 空白鍵", "⌃⌥ Space"), key: kVK_Space, modifiers: controlKey | optionKey),
        Choice(title: "⌃⌥ L", key: kVK_ANSI_L, modifiers: controlKey | optionKey),
        Choice(title: "⌥⌘ L", key: kVK_ANSI_L, modifiers: optionKey | cmdKey)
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
            guard !choice.isSystemShortcut, installHandler() else { return false }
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
    var onReset: (() -> Void)?
    var onAppearanceChange: (() -> Void)?
    weak var updates: Updates?
    @objc private func toggleChecks(_ sender: NSMenuItem) {
        defaults.set(sender.state == .on, forKey: "disableUpdateChecks")
        updateMenu()
    }
    var onPinchChange: ((Bool) -> Bool)?
    var pinchEnabled: Bool { defaults.bool(forKey: "fourFingerPinch") }
    var columns: Int { preference("columns", in: 5...9, fallback: 7) }
    var rows: Int { preference("rows", in: 4...7, fallback: 5) }
    var showMenuBarIcon: Bool { !defaults.bool(forKey: "hideMenuBarIcon") }
    var hasVisibleSettings: Bool { panel?.isVisible == true }

    private let defaults = UserDefaults.standard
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
    private let pinchInstructions = tr("用拇指和另外三指向內捏合以開啟 LunchPad，向外張開以關閉。",
                                       "Pinch in with your thumb and three fingers to open. Spread to close.")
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
            icon.accessibilityDescription = "LunchPad"
            item.button?.image = icon
            item.button?.toolTip = "LunchPad"
            statusItem = item
        }
        let menu = NSMenu()
        var label = tr("顯示或隱藏 LunchPad", "Show or Hide LunchPad")
        if let active = shortcut.active { label += "    " + shortcut.choices[active].title }
        menu.addItem(withTitle: label, action: #selector(toggleLauncher), keyEquivalent: "").target = self
        if shortcutConflict {
            menu.addItem(withTitle: tr("快速鍵無法使用", "Shortcut unavailable"), action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        let pinch = menu.addItem(withTitle: tr("四指捏合手勢", "Four-Finger Pinch"),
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
        menu.addItem(withTitle: tr("結束 LunchPad", "Quit LunchPad"), action: #selector(quit), keyEquivalent: "q").target = self
        statusItem?.menu = menu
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
        defaults.set(enabled, forKey: "fourFingerPinch")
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

    private func refreshPanel() {
        refreshPinchStatus()
        shortcutPicker.selectItem(at: shortcutIndex)
        cornerPicker.selectItem(at: corner.rawValue)
        columnsPicker.selectItem(at: columns - 5)
        rowsPicker.selectItem(at: rows - 4)
        dockSwitch.state = showDock ? .on : .off
        menuSwitch.state = showMenuBarIcon ? .on : .off
        loginSwitch.state = SMAppService.mainApp.status == .enabled ? .on : .off
        countLabel.stringValue = tr("每頁最多 \(columns * rows) 個項目", "Up to \(columns * rows) items per page")
        shortcutHint.textColor = shortcutConflict ? .systemRed : .secondaryLabelColor
        if shortcutConflict {
            shortcutHint.stringValue = tr("此快速鍵無法使用，請選擇其他組合。",
                                         "This shortcut is unavailable. Choose another combination.")
        } else if shortcut.active == 1 {
            shortcutHint.stringValue = tr("部分鍵盤需同時按住 fn 和 F4。", "On some keyboards, hold Fn while pressing F4.")
        } else {
            shortcutHint.stringValue = tr("選擇螢幕角落後，將游標停在該處即可顯示或隱藏 LunchPad。",
                                         "Choose a screen corner and pause there to show or hide LunchPad.")
        }
    }

    @objc private func changeShortcut() {
        let index = shortcutPicker.indexOfSelectedItem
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
        let service = SMAppService.mainApp
        do {
            if loginSwitch.state == .on {
                if service.status != .requiresApproval { try service.register() }
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } else {
                try service.unregister()
            }
        } catch {
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else {
                alert(title: tr("無法變更登入項目", "Couldn’t Update Login Item"), message: error.localizedDescription)
            }
        }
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
                  message: tr("請重新啟動 LunchPad 後再試一次。", "Restart LunchPad and try again."))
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

    private func alert(title: String, message: String) {
        guard let panel else { return }
        let warning = NSAlert()
        warning.messageText = title
        warning.informativeText = message
        warning.beginSheetModal(for: panel)
    }

    @objc private func resetLayout() {
        guard let panel else { return }
        let warning = NSAlert()
        warning.messageText = tr("要重置 LunchPad 排列嗎？", "Reset LunchPad Layout?")
        warning.informativeText = tr("這會解散 LunchPad 檔案夾並恢復預設排列，所有 App 都會保留。",
                                     "This removes LunchPad folders and restores the default order. All apps are kept.")
        warning.addButton(withTitle: tr("取消", "Cancel")).keyEquivalent = "\r"
        warning.addButton(withTitle: tr("重置排列", "Reset Layout")).hasDestructiveAction = true
        warning.beginSheetModal(for: panel) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.onReset?() }
        }
    }

    private func makePanel() -> NSWindow {
        let width: CGFloat = 416
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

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
        let cornerTitle = tr("螢幕角落", "Hot corner")
        configure(cornerPicker, cornerTitle, Corner.allCases.map(\.title), #selector(changeCorner))
        for picker in [shortcutPicker, cornerPicker] {
            picker.widthAnchor.constraint(equalToConstant: 148).isActive = true
        }
        row(NSTextField(labelWithString: keyTitle), shortcutPicker)
        row(NSTextField(labelWithString: cornerTitle), cornerPicker)
        note(shortcutHint)
        separator()
        switchRow(tr("四指捏合手勢", "Four-finger pinch"), pinchSwitch, #selector(changePinch(_:)))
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
        switchRow(tr("登入時打開 LunchPad", "Open LunchPad at login"), loginSwitch, #selector(changeLogin))
        switchRow(tr("在 Dock 顯示", "Show in Dock"), dockSwitch, #selector(changeDock))
        switchRow(tr("在選單列顯示", "Show in menu bar"), menuSwitch, #selector(changeMenu))
        separator()
        heading(tr("排列", "Layout"))
        configure(columnsPicker, tr("欄數", "Columns"), (5...9).map { tr("\($0) 欄", "\($0) columns") }, #selector(changeGrid))
        configure(rowsPicker, tr("列數", "Rows"), (4...7).map { tr("\($0) 列", "\($0) rows") }, #selector(changeGrid))
        let dimensions = NSStackView(views: [columnsPicker, NSTextField(labelWithString: "×"), rowsPicker])
        row(NSTextField(labelWithString: tr("圖像格線", "Icon grid")), dimensions)
        countLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        countLabel.textColor = .secondaryLabelColor
        row(countLabel, NSButton(title: tr("重置排列…", "Reset Layout…"), target: self, action: #selector(resetLayout)))
        separator()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let name = NSTextField(labelWithString: "LunchPad " + version)
        name.textColor = .secondaryLabelColor
        let check = NSButton(title: tr("檢查更新…", "Check for Updates…"), target: updates, action: #selector(Updates.checkNow))
        row(name, NSStackView(views: [check, NSButton(title: tr("結束 LunchPad", "Quit LunchPad"), target: self, action: #selector(quit))]))

        refreshPanel()
        let size = NSSize(width: width + 48, height: ceil(stack.fittingSize.height) + 42)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = tr("LunchPad 設定", "LunchPad Settings")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        if let view = window.contentView {
            view.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
                stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 18)
            ])
        }
        window.center()
        return window
    }
}
