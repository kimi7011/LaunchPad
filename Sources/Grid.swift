import AppKit

struct GridMetrics {
    let area: NSRect
    let columns: Int
    let rows: Int
    var capacity: Int { columns * rows }
    var width: CGFloat { area.width / CGFloat(columns) }
    var height: CGFloat { area.height / CGFloat(rows) }
    var iconSize: CGFloat { max(20, min(width * 0.76, height - 23, 140).rounded(.down)) }
    var font: CGFloat { max(10, min(13, (height * 0.115).rounded())) }

    func cell(_ index: Int) -> NSRect {
        NSRect(x: area.minX + CGFloat(index % columns) * width,
               y: area.minY + CGFloat(index / columns) * height,
               width: width, height: height).integral
    }

    func index(at p: NSPoint, continuous: Bool = false) -> Int {
        let col = min(columns - 1, max(0, Int((p.x - area.minX) / width)))
        let row = min(continuous ? 50000 : rows - 1, max(0, Int((p.y - area.minY) / height)))
        return col + row * columns
    }
}

final class TileView: Canvas {
    let tile: Tile
    let label: String
    let images: [NSImage]
    let metrics: GridMetrics
    let canRemove: Bool
    var slot = 0
    var showsLabel = true
    var selected = false { didSet { needsDisplay = true } }
    var dropTarget = false { didSet { needsDisplay = true } }
    var onPress: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    var onMouse: ((NSEvent, Bool) -> Void)?
    var jiggle = false {
        didSet {
            if jiggle && !reduceMotion {
                let anim = CAKeyframeAnimation(keyPath: "transform.rotation.z")
                anim.values = [-0.018, 0.018, -0.018]
                anim.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
                anim.duration = Double.random(in: 0.21...0.27)
                anim.repeatCount = .infinity
                layer?.add(anim, forKey: "jiggle")
            } else { layer?.removeAnimation(forKey: "jiggle") }
            needsDisplay = true
        }
    }

    init(tile: Tile, label: String, images: [NSImage], metrics: GridMetrics, canRemove: Bool) {
        self.tile = tile
        self.label = label
        self.images = images
        self.metrics = metrics
        self.canRemove = canRemove
        super.init()
        toolTip = label
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tile.isFolder ? tr("檔案夾，", "Folder, ") + label : label)
    }

    var iconRect: NSRect {
        let s = metrics.iconSize
        return NSRect(x: (bounds.midX - s/2).rounded(), y: (bounds.midY - (s + (showsLabel ? metrics.font + 2 : 0))/2).rounded(),
                      width: s, height: s)
    }
    var removeRect: NSRect { NSRect(x: iconRect.minX + 1, y: iconRect.minY + 1, width: 19, height: 19) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        let r = iconRect.insetBy(dx: 0, dy: -2)
        if r.contains(p) || (p.y > r.maxY && p.y < r.maxY + metrics.font + 6 &&
                              abs(p.x - r.midX) < min(bounds.width / 2 - 4, max(30, r.width * 0.62))) { return self }
        return nil
    }

    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        let remove = jiggle && canRemove && removeRect.contains(convert(event.locationInWindow, from: nil))
        onMouse?(event, remove)
    }
    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }

    override func draw(_ dirtyRect: NSRect) {
        let icon = iconRect
        if selected || dropTarget {
            let r = icon.insetBy(dx: -3, dy: -3)
            let path = NSBezierPath(roundedRect: r, xRadius: r.width * 0.23, yRadius: r.height * 0.23)
            NSColor.white.withAlphaComponent(dropTarget ? 0.34 : 0.21).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(dropTarget ? 0.85 : 0.45).setStroke()
            path.lineWidth = dropTarget ? 2 : 1
            path.stroke()
        }
        if tile.isFolder {
            let folder = icon.insetBy(dx: icon.width * 0.098, dy: icon.height * 0.098)
            let path = NSBezierPath(roundedRect: folder, xRadius: folder.width * 0.225, yRadius: folder.width * 0.225)
            NSColor.white.withAlphaComponent(0.27).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.25).setStroke()
            path.stroke()
            let side = folder.width * 0.278
            for (i, image) in images.prefix(9).enumerated() {
                let x = folder.midX + CGFloat(i % 3 - 1) * side - side/2
                let y = folder.midY + CGFloat(i / 3 - 1) * side - side/2
                draw(image, in: NSRect(x: x, y: y, width: side, height: side))
            }
        } else if let image = images.first { draw(image, in: icon) }

        let shadow = NSShadow()
        shadow.shadowBlurRadius = 3
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.78)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: metrics.font, weight: .medium),
                                                   .foregroundColor: NSColor.white, .paragraphStyle: p, .shadow: shadow]
        let y = icon.maxY - 1
        if showsLabel { (label as NSString).draw(in: NSRect(x: 3, y: y, width: bounds.width - 6, height: metrics.font + 6),
                                 withAttributes: attrs) }
        if jiggle && canRemove {
            NSColor(white: 0.94, alpha: 1).setFill()
            NSBezierPath(ovalIn: removeRect).fill()
            let cross = NSBezierPath()
            for sign: CGFloat in [-1, 1] {
                cross.move(to: NSPoint(x: removeRect.midX - 3.25, y: removeRect.midY - 3.25 * sign))
                cross.line(to: NSPoint(x: removeRect.midX + 3.25, y: removeRect.midY + 3.25 * sign))
            }
            cross.lineWidth = 1.6
            cross.lineCapStyle = .round
            NSColor.darkGray.setStroke()
            cross.stroke()
        }
    }
    private func draw(_ image: NSImage, in rect: NSRect) {
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}
