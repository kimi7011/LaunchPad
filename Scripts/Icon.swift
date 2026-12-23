// Standalone vector artwork. Draw in a 1024-point canvas, then supersample small sizes.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: channels + [alpha])!
}

// Each quarter joins the straight edges with two smooth, mirrored cubic curves.
func squircle(_ rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    for quarter in 0..<4 {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let xy = [(x, y), (1 - y, x), (1 - x, 1 - y), (y, 1 - x)][quarter]
            return CGPoint(x: rect.minX + xy.0 * rect.width, y: rect.minY + xy.1 * rect.height)
        }
        if quarter == 0 { path.move(to: point(0.36, 0)) }
        path.addLine(to: point(0.64, 0))
        path.addCurve(to: point(0.927, 0.073),
                      control1: point(0.802, 0), control2: point(0.872, 0.018))
        path.addCurve(to: point(1, 0.36),
                      control1: point(0.982, 0.128), control2: point(1, 0.198))
    }
    path.closeSubpath()
    return path
}

func bitmap(_ pixels: Int) -> CGContext {
    CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
              bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

let spectrum = [
    (0xFF7660, 0xEE2248), (0xFFBD55, 0xFF6F0E), (0xFFF189, 0xFFB309),
    (0x57DBFF, 0x008AF3), (0x4BF0D8, 0x00B5A0), (0x93EE68, 0x27BF47),
    (0x779CFF, 0x3747E6), (0xCD8AFF, 0x842DEA), (0xFF89C9, 0xEB2780)
]

func artwork(for pixels: Int) -> CGImage {
    let c = bitmap(1024)
    c.translateBy(x: 0, y: 1024)
    c.scaleBy(x: 1, y: -1)

    func shade(_ rect: CGRect, _ colors: [CGColor], slant: CGFloat = 0) {
        c.saveGState()
        c.addPath(squircle(rect))
        c.clip()
        let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
        c.drawLinearGradient(gradient,
                             start: CGPoint(x: rect.midX - slant, y: rect.minY),
                             end: CGPoint(x: rect.midX + slant, y: rect.maxY),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    func shadow(_ rect: CGRect, dy: CGFloat, blur: CGFloat, opacity: CGFloat, tint: Int = 0x111A31) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -dy), blur: blur, color: rgb(tint, opacity))
        c.addPath(squircle(rect))
        c.setFillColor(rgb(0x737E91))
        c.fillPath()
        c.restoreGState()
    }

    // A silver plate with a graphite edge and a narrow polished rim.
    let small = pixels <= 32
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    shadow(plate, dy: 16, blur: 28, opacity: 0.32)
    shadow(plate, dy: 4, blur: 8, opacity: 0.21)
    shade(plate, [rgb(0xECEFF5), rgb(0xBEC7D3), rgb(0x808C9D)])
    let face = CGRect(x: 102, y: 101, width: 820, height: 817)
    shade(face, [rgb(0xFFFFFF), rgb(0xDBE1EA), rgb(0xC7CED8)])
    shade(face.insetBy(dx: 4, dy: 4), [rgb(0xF9FBFE), rgb(0xDBE1E8), rgb(0xACB6C5)], slant: 62)

    // Maintain clear gaps between the nine tiles even in Finder's smallest list view.
    let step: CGFloat = small ? 224 : 218
    let size: CGFloat = small ? 184 : 174
    for (i, pair) in spectrum.enumerated() {
        let x = 512 + CGFloat(i % 3 - 1) * step - size / 2
        let y = 508 + CGFloat(i / 3 - 1) * step - size / 2
        let tile = CGRect(x: x, y: y, width: size, height: size)
        shadow(tile, dy: 11, blur: 24, opacity: 0.22, tint: pair.1)
        shadow(tile, dy: 6, blur: 10, opacity: 0.24)
        shadow(tile, dy: 2, blur: 3, opacity: 0.15)
        shade(tile, [rgb(pair.0), rgb(pair.1)])
        shade(tile, [rgb(0xFFFFFF, 0.47), rgb(0x282747, 0.04), rgb(0x201535, 0.33)])
        let top = CGRect(x: x + 1, y: y + 1, width: size - 2, height: size - 5)
        shade(top, [rgb(pair.0), rgb(pair.1)], slant: 13)
        shade(top, [rgb(0xFFFFFF, 0.53), rgb(0xFFFFFF, 0.01), rgb(0xFFFFFF, 0.08)])
        shade(top.insetBy(dx: 2, dy: 2), [rgb(pair.0), rgb(pair.1)], slant: 13)
    }
    return c.makeImage()!
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let full = artwork(for: 1024)
let compact = artwork(for: 32)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = bitmap(pixels)
        context.interpolationQuality = .high
        context.draw(pixels <= 32 ? compact : full,
                     in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let suffix = scale == 2 ? "@2x" : ""
        let url = output.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(writer), "Could not write \(url.path)")
    }
}
