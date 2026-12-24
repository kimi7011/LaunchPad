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
    private var strength: Int?
    private var sourceHour: Int?
    private var request = UUID()

    func load(for screen: NSScreen, blur: Int = 15) {
        let url = NSWorkspace.shared.desktopImageURL(for: screen)
        let date = try? url?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let hour = Calendar.current.component(.hour, from: Date())
        if strength == blur && source == url && date == sourceDate && image != nil && sourceHour == hour { return }
        strength = blur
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
                                           kCGImageSourceThumbnailMaxPixelSize: blur == 0 ? 2560 : 640,
                                           kCGImageSourceCreateThumbnailWithTransform: true]
            // Approximate a solar wallpaper's time of day without requesting location access.
            let count = CGImageSourceGetCount(src)
            let solar = url.pathExtension.lowercased() == "heic" && count >= 8
            let index = solar ? hour * count / 24 : CGImageSourceGetPrimaryImageIndex(src)
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, index, options as CFDictionary) else { return }
            let original = CIImage(cgImage: thumb)
            let blurred = blur == 0 ? original : original.clampedToExtent().applyingGaussianBlur(sigma: CGFloat(blur))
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
    private var hues = [URL: Double]()
    private var date = Date()
    private var appearance = ""
    func invalidate() {
        cache.removeAllObjects()
        hues.removeAll()
    }

    func refreshIfNeeded() {
        let theme = NSApp.effectiveAppearance.name.rawValue
        if theme != appearance || !Calendar.current.isDateInToday(date) {
            invalidate()
            date = Date()
            appearance = theme
        }
    }

    func hue(_ app: AppRecord) -> Double {
        if let value = hues[app.url] { return value }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 12,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let gc = NSGraphicsContext(bitmapImageRep: bitmap) else { return 2 }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        get(app).draw(in: NSRect(x: 0, y: 0, width: 12, height: 12))
        NSGraphicsContext.restoreGraphicsState()
        var buckets = Array(repeating: 0.0, count: 24)
        var light = 0.0
        for i in 1...10 {
            for j in 1...10 {
                guard let c = bitmap.colorAt(x: i, y: j)?.usingColorSpace(.deviceRGB) else { continue }
                let bin = Int((c.hueComponent * 24).rounded()) % 24
                buckets[bin] += c.alphaComponent * c.saturationComponent * c.brightnessComponent
                light += c.brightnessComponent
            }
        }
        let maximum = buckets.max() ?? 0
        let value = maximum < 2 ? 1 + light / 100 : Double(buckets.firstIndex(of: maximum) ?? 0) / 24
        hues[app.url] = value
        return value
    }

    func get(_ app: AppRecord) -> NSImage {
        if let icon = cache.object(forKey: app.url as NSURL) { return icon }
        let icon: NSImage
        if app.bundleID.lowercased() == "com.apple.ical" {
            icon = Self.calendar(date)
        } else {
            var image = NSImage()
            NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
                image = NSWorkspace.shared.icon(forFile: app.url.resolvingSymlinksInPath().path)
            }
            icon = image
        }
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
                let r = cell.convert(cell.iconRect, to: home)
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

final class GlassBackground: Canvas {
    func configure(strength: Int, compact: Bool) {
        let tint = NSColor.black.withAlphaComponent(0.10 + 0.006 * CGFloat(strength))
        if #available(macOS 26.0, *) {
            let view = subviews.first as? NSGlassEffectView ?? NSGlassEffectView()
            view.style = strength < 40 ? .clear : .regular
            view.tintColor = tint
            view.cornerRadius = compact ? 30 : 0
            view.frame = bounds
            if view.superview == nil { addSubview(view) }
        } else {
            let view = subviews.first as? NSVisualEffectView ?? NSVisualEffectView()
            view.material = .hudWindow
            view.blendingMode = .behindWindow
            view.state = .active
            view.wantsLayer = true
            view.layer?.backgroundColor = tint.cgColor
            view.frame = bounds
            if view.superview == nil { addSubview(view) }
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension AppIcons {
    static func calendar(_ date: Date) -> NSImage {
        let weekday = date.formatted(.dateTime.weekday(.abbreviated)).uppercased()
        let day = String(Calendar.current.component(.day, from: date))
        return NSImage(size: NSSize(width: 128, height: 128), flipped: false) { _ in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: NSRect(x: 12, y: 12, width: 104, height: 104), xRadius: 24, yRadius: 24).fill()
            func draw(_ text: String, y: CGFloat, font: NSFont, color: NSColor) {
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let size = (text as NSString).size(withAttributes: attrs)
                (text as NSString).draw(at: NSPoint(x: 64 - size.width / 2, y: y - size.height / 2), withAttributes: attrs)
            }
            draw(weekday, y: 94, font: .systemFont(ofSize: 18, weight: .semibold), color: .systemRed)
            draw(day, y: 52, font: .systemFont(ofSize: 64, weight: .light), color: .black)
            return true
        }
    }
}

extension AppIcons {
    static func rocket() -> NSImage {
        NSImage(size: NSSize(width: 512, height: 512), flipped: false) { _ in
            let tile = NSBezierPath(roundedRect: NSRect(x: 48, y: 48, width: 416, height: 416), xRadius: 98, yRadius: 98)
            NSGradient(colors: [.systemTeal, .systemBlue, .systemIndigo])?.draw(in: tile, angle: -63)
            let transform = NSAffineTransform()
            transform.translateX(by: 256, yBy: 250)
            transform.rotate(byDegrees: -36)
            transform.concat()
            let body = NSBezierPath()
            body.move(to: NSPoint(x: 0, y: 182))
            body.curve(to: NSPoint(x: 56, y: -15), controlPoint1: NSPoint(x: 43, y: 135), controlPoint2: NSPoint(x: 80, y: 65))
            for (x, y) in [(102,-64), (102,-120), (45,-75), (-45,-75), (-102,-120), (-102,-64), (-56,-15)] {
                body.line(to: NSPoint(x: x, y: y))
            }
            body.curve(to: NSPoint(x: 0, y: 182), controlPoint1: NSPoint(x: -80, y: 65), controlPoint2: NSPoint(x: -43, y: 135))
            body.close()
            body.appendOval(in: NSRect(x: -28, y: 24, width: 56, height: 56))
            body.windingRule = .evenOdd
            NSColor.white.setFill()
            body.fill()
            let flame = NSBezierPath()
            flame.move(to: NSPoint(x: -26, y: -91))
            flame.line(to: NSPoint(x: 26, y: -91))
            flame.line(to: NSPoint(x: 0, y: -165))
            flame.close()
            NSColor.systemYellow.setFill()
            flame.fill()
            return true
        }
    }
}
