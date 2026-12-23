import AppKit
import CoreImage
import ImageIO

private let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
func tr(_ zh: String, _ en: String) -> String { chinese ? zh : en }

@MainActor
var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

class Canvas: NSView {
    override var isFlipped: Bool { true }
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func appear(from scale: CGFloat = 1.08, duration: TimeInterval = 0.19) {
        guard !reduceMotion, let layer else { return }
        let transform = CABasicAnimation(keyPath: "transform")
        var t = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        transform.fromValue = NSValue(caTransform3D: CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0))
        transform.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        transform.duration = duration
        transform.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(transform, forKey: "enter")
    }
}

final class Wallpaper: Canvas {
    private var image: NSImage?
    private var source: URL?
    private var sourceDate: Date?
    private var sourceHour: Int?
    private var request = UUID()

    func load(for screen: NSScreen) {
        let url = NSWorkspace.shared.desktopImageURL(for: screen)
        let date = try? url?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let hour = Calendar.current.component(.hour, from: Date())
        if source == url && date == sourceDate && image != nil && sourceHour == hour { return }
        source = url
        sourceDate = date
        sourceHour = hour
        request = UUID()
        let ticket = request
        image = nil
        needsDisplay = true
        guard let url, url.isFileURL, !url.path.hasPrefix("/Volumes/") else { return }
        // Downsample before applying the blur. No screen capture or window enumeration.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                           kCGImageSourceThumbnailMaxPixelSize: 640,
                                           kCGImageSourceCreateThumbnailWithTransform: true]
            // Approximate a solar wallpaper's time of day without requesting location access.
            let count = CGImageSourceGetCount(src)
            let solar = url.pathExtension.lowercased() == "heic" && count >= 8
            let index = solar ? hour * count / 24 : CGImageSourceGetPrimaryImageIndex(src)
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, index, options as CFDictionary) else { return }
            let original = CIImage(cgImage: thumb)
            let blurred = original.clampedToExtent().applyingGaussianBlur(sigma: 15)
            let ci = CIContext(options: [.cacheIntermediates: false])
            guard let result = ci.createCGImage(blurred, from: original.extent) else { return }
            DispatchQueue.main.async {
                guard let self, self.request == ticket else { return }
                self.image = NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height))
                if !reduceMotion {
                    let transition = CATransition()
                    transition.duration = 0.22
                    self.layer?.add(transition, forKey: "background")
                }
                self.needsDisplay = true
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let image {
            let s = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let w = image.size.width * s, h = image.size.height * s
            image.draw(in: NSRect(x: bounds.midX - w/2, y: bounds.midY - h/2, width: w, height: h),
                       from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            NSColor.black.withAlphaComponent(0.38).setFill()
            bounds.fill()
        } else {
            let colors = [NSColor(srgbRed: 0.06, green: 0.16, blue: 0.31, alpha: 1),
                          NSColor(srgbRed: 0.15, green: 0.37, blue: 0.51, alpha: 1),
                          NSColor(srgbRed: 0.35, green: 0.26, blue: 0.49, alpha: 1),
                          NSColor(srgbRed: 0.18, green: 0.14, blue: 0.26, alpha: 1)]
            NSGradient(colors: colors)?.draw(in: bounds, angle: 46)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class AppIcons {
    private let cache = NSCache<NSURL, NSImage>()
    init() { cache.countLimit = 180 }
    func get(_ app: AppRecord) -> NSImage {
        if let icon = cache.object(forKey: app.url as NSURL) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: app.url.resolvingSymlinksInPath().path)
        icon.size = NSSize(width: 128, height: 128)
        cache.setObject(icon, forKey: app.url as NSURL)
        return icon
    }
}

/// Render only our own icons, at low resolution, so the folder can be read over a soft background.
final class FolderBackdrop: NSImageView {
    private let context = CIContext(options: [.cacheIntermediates: false])
    func soften(_ cells: [TileView], over home: NSView) {
        frame = home.frame
        imageScaling = .scaleAxesIndependently
        let ratio: CGFloat = 0.25
        let size = NSSize(width: bounds.width * ratio, height: bounds.height * ratio)
        let mini = NSImage(size: size, flipped: true) { _ in
            for cell in cells {
                guard let icon = cell.images.first else { continue }
                let r = cell.iconRect.offsetBy(dx: cell.frame.minX, dy: cell.frame.minY)
                let dest = NSRect(x: r.minX * ratio, y: r.minY * ratio, width: r.width * ratio, height: r.height * ratio)
                icon.draw(in: dest, from: .zero, operation: .sourceOver, fraction: 0.72, respectFlipped: true, hints: nil)
            }
            return true
        }
        guard let iconGrid = mini.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let input = CIImage(cgImage: iconGrid)
        let radius = 19 * input.extent.width / bounds.width
        let blurred = input.applyingGaussianBlur(sigma: radius)
        if let cg = context.createCGImage(blurred, from: blurred.extent) {
            frame = home.frame.insetBy(dx: -57, dy: -57)
            image = NSImage(cgImage: cg, size: bounds.size)
        }
    }
}

final class SearchBar: Canvas {
    let field = NSTextField()
    private let glass = NSImageView()
    private let hint = NSTextField(labelWithString: tr("搜尋", "Search"))
    private let clear = NSButton()
    var onClear: (() -> Void)?
    var empty: Bool { field.stringValue.isEmpty }
    private var explicitFocus = false

    override init() {
        super.init()
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.16).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
        appearance = NSAppearance(named: .darkAqua)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .white
        field.font = .systemFont(ofSize: 13)
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(tr("搜尋 App", "Search apps"))
        hint.textColor = .white.withAlphaComponent(0.82)
        hint.font = field.font
        hint.sizeToFit()
        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        glass.contentTintColor = hint.textColor
        clear.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: tr("清除搜尋", "Clear search"))
        clear.isBordered = false
        clear.target = self
        clear.action = #selector(reset)
        clear.contentTintColor = hint.textColor
        [hint, glass, field, clear].forEach { addSubview($0) }
    }

    @objc func reset() {
        field.stringValue = ""
        window?.makeFirstResponder(field)
        explicitFocus = false
        update()
        onClear?()
    }

    func update() {
        let idle = empty && !explicitFocus
        hint.isHidden = !idle
        clear.isHidden = empty
        let start = idle ? (bounds.width - hint.frame.width - 17) / 2 : 7
        glass.frame = NSRect(x: start.rounded(), y: bounds.midY - 7, width: 14, height: 14)
        hint.setFrameOrigin(NSPoint(x: glass.frame.maxX + 3, y: (bounds.midY - hint.frame.height / 2).rounded()))
        let h = field.intrinsicContentSize.height
        field.frame = NSRect(x: 24, y: (bounds.midY - h/2).rounded(), width: bounds.width - 48, height: h)
        clear.frame = NSRect(x: bounds.width - 23, y: bounds.midY - 10, width: 20, height: 20)
        (field.currentEditor() as? NSTextView)?.insertionPointColor = idle ? .clear : .white
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === clear || hit.isDescendant(of: clear) { return hit }
        if NSApp.currentEvent?.type == .leftMouseDown && !explicitFocus {
            explicitFocus = true
            update()
        }
        return hit === glass || hit === hint || hit === self ? field : hit
    }
}

final class PageDots: Canvas {
    var count = 1
    var current = 0
    var select: ((Int) -> Void)?
    func configure(pages: Int, page: Int, center: NSPoint) {
        count = pages
        current = page
        let width = CGFloat(pages) * 18
        frame = NSRect(x: center.x - width/2, y: center.y - 13, width: width, height: 26).integral
        isHidden = count <= 1
        needsDisplay = true
        setAccessibilityElement(true)
        setAccessibilityRole(.incrementor)
        setAccessibilityLabel(tr("頁面", "Page"))
        setAccessibilityValue("\(page + 1) / \(pages)")
    }

    override func draw(_ dirtyRect: NSRect) {
        for i in 0..<count {
            NSColor.white.withAlphaComponent(i == current ? 0.96 : 0.38).setFill()
            NSBezierPath(ovalIn: NSRect(x: CGFloat(i * 18 + 6), y: bounds.midY - 3, width: 6, height: 6)).fill()
        }
    }
    override func mouseDown(with event: NSEvent) { select?(Int(convert(event.locationInWindow, from: nil).x / 18)) }
    override func accessibilityPerformIncrement() -> Bool { select?(current + 1); return true }
    override func accessibilityPerformDecrement() -> Bool { select?(current - 1); return true }
}
