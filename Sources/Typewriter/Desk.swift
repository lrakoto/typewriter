import AppKit

/// Measurements in points at 17 pt type. Keep the hardware in proportion
/// to the letters, and leave about six lines of paper below the rail.
struct DeskGeometry {
    let size: CGSize
    let typeSize: CGFloat
    var scale: CGFloat { typeSize / 17 }
    var axis: CGFloat { (size.height - min(size.height * 0.22, 148 * scale)).rounded() }
    var leading: CGFloat { typeSize * 1.46 }
    var lineTop: CGFloat { (axis - 61 * scale).rounded() }
    var margin: CGFloat { max(48 * scale, (size.width - 63.5 * typeSize * 0.6) / 2) }
}

/// Paint the desk in flipped view coordinates. The projection is computed
/// once per palette. Only its position changes with each keystroke.
final class Desk {
    private var lamp: CGImage?
    private var palette: PaperTheme?
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func bitmap(_ width: Int, _ height: Int, _ sample: (Int, Int) -> SIMD4<Double>) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let rgba = sample(x, y)
                let offset = (y * width + x) * 4
                for i in 0...3 {
                    pixels[offset + i] = UInt8(clamping: Int(rgba[i].rounded()))
                }
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)!
    }

    // A short slit emits a wide beam. The penumbra grows with distance
    // from the aperture, independently of the falloff along the paper.
    private static func projection(night: Bool) -> CGImage {
        bitmap(800, 400) { x, y in
            let across = abs(2 * Double(x) - 799)
            let up = 2 * Double(y) + 1
            let edge = 54 + 2.05 * up
            let blur = 11 + 0.58 * up
            let aperture = 0.5 + 0.5 * erf((edge - across) / blur)
            let radius = hypot(across * 1.09, up)
            let fade = exp(-pow(radius / 354, 2))
            let core = exp(-radius / 94)
            let color = SIMD4<Double>(247 - 8 * core, 218 + 23 * core, 158 + 60 * core, 255)
            return color * (aperture * fade * (night ? 0.28 : 0.95))
        }
    }

    private static let tooth: CGImage = {
        var random: UInt32 = 93
        return bitmap(192, 192) { _, _ in
            random = 1664525 &* random &+ 1013904223
            let value = Double(random >> 24)
            return SIMD4(value, value, value, 255)
        }
    }()

    func draw(_ c: CGContext, geometry g: DeskGeometry, x: CGFloat, theme: PaperTheme,
              pointer: CGPoint?, strike: CGFloat) {
        let bounds = CGRect(origin: .zero, size: g.size)
        let night = theme == .midnight
        let parchment = theme == .parchment
        let axis = g.axis
        c.saveGState()
        c.clip(to: bounds)
        // Cool reflected light on the left side of the sheet.
        let shades: [UInt32] = night ? [0x333843, 0x24252b, 0x151518] :
            parchment ? [0xb7a28a, 0x9b8d79, 0x817062] : [0x878c9b, 0x7e808a, 0x656469]
        ramp(c, bounds, shades, horizontal: true)
        c.saveGState()
        c.translateBy(x: bounds.width * 0.13, y: axis * 0.34)
        c.scaleBy(x: bounds.width * 0.80, y: axis * 0.86)
        let reflection = color(parchment ? 0xffecd0 : 0xe0ebff)
        let wash = gradient([reflection.withAlphaComponent(night ? 0.09 : 0.70), reflection.withAlphaComponent(0)])
        c.drawRadialGradient(wash, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
        c.restoreGState()
        let shade = color(0x241f26)
        c.drawLinearGradient(gradient([shade.withAlphaComponent(0.47), shade.withAlphaComponent(0.02), shade.withAlphaComponent(0)], [0,0.48,1]),
                             start: .zero, end: CGPoint(x: 0, y: axis), options: [])
        let apron = color(parchment ? 0xffddb3 : 0xcddaff)
        c.drawLinearGradient(gradient([apron.withAlphaComponent(0), apron.withAlphaComponent(night ? 0.07 : 0.23)]),
                             start: CGPoint(x: 0, y: axis), end: CGPoint(x: 0, y: bounds.maxY), options: [])
        if palette != theme || lamp == nil {
            palette = theme
            lamp = Self.projection(night: night)
        }
        if let lamp {
            let s = g.scale
            c.interpolationQuality = .high
            c.draw(lamp, in: CGRect(x: x - 800*s, y: axis - 813*s, width: 1600*s, height: 800*s))
        }
        if let pointer, pointer.y < axis {
            let light = gradient([color(0xfff5d4).withAlphaComponent(night ? 0.20 : 0.64),
                                  color(0xffefc2).withAlphaComponent(night ? 0.12 : 0.37),
                                  color(0xffe5ae).withAlphaComponent(0)], [0, 0.45, 1])
            c.saveGState()
            c.clip(to: CGRect(x: 0, y: 0, width: bounds.width, height: axis))
            c.drawRadialGradient(light, startCenter: pointer, startRadius: 0,
                                 endCenter: pointer, endRadius: 135 * g.scale, options: [])
            c.restoreGState()
        }

        c.saveGState()
        c.setAlpha(0.024)
        c.setBlendMode(.softLight)
        c.draw(Self.tooth, in: CGRect(x: 0, y: 0, width: 144, height: 144), byTiling: true)
        c.restoreGState()

        c.translateBy(x: x, y: axis)
        c.scaleBy(x: g.scale, y: g.scale)
        let rail = CGRect(x: -x/g.scale, y: -6, width: bounds.width/g.scale, height: 12)
        // Draw the rail's cast shadow in page coordinates. Window and
        // offscreen bitmap contexts use opposite device-space Y axes.
        let shadow = color(0x100e19)
        c.drawLinearGradient(gradient([shadow.withAlphaComponent(0.30), shadow.withAlphaComponent(0.11), shadow.withAlphaComponent(0)], [0,0.34,1]),
                             start: CGPoint(x: 0, y: rail.maxY), end: CGPoint(x: 0, y: rail.maxY + 9), options: [])
        ramp(c, rail, [0x27262d,0x52515a,0x797983,0x47474e,0x2b2b32,0x1d1c22,0x37363c],
             [0,0.13,0.20,0.30,0.59,0.91,1])
        c.setFillColor(color(0xffffff, 0.20).cgColor)
        c.fill(CGRect(x: rail.minX, y: -6.5, width: rail.width, height: 0.6))
        carriage(c, night: night, strike: strike)
        c.restoreGState()
    }

    private func carriage(_ c: CGContext, night: Bool, strike: CGFloat) {
        let stem = CGRect(x: -1.2, y: -31 - strike, width: 2.4, height: 21 + strike)
        ramp(c, stem, [0x3b3935,0x8c8980,0x454441], horizontal: true)
        let head = CGRect(x: -8, y: -33 - strike, width: 16, height: 4)
        c.setFillColor(color(night ? 0xe6dabe : 0x393731).cgColor)
        c.addPath(CGPath(roundedRect: head, cornerWidth: 0.7, cornerHeight: 0.7, transform: nil))
        c.fillPath()

        let rect = CGRect(x: -40, y: -14, width: 80, height: 28)
        let body = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        for radius in 0...5 {
            let spread = CGFloat(radius) * 0.75
            let footprint = rect.offsetBy(dx: 0, dy: 2.3).insetBy(dx: -spread, dy: -spread)
            c.addPath(CGPath(roundedRect: footprint, cornerWidth: 14 + spread, cornerHeight: 14 + spread, transform: nil))
            c.setFillColor(color(0x070711, 0.12 - CGFloat(radius) * 0.02).cgColor)
            c.fillPath()
        }
        c.saveGState()
        c.addPath(body)
        c.clip()
        ramp(c, rect, night ? [0x81818a,0x55545b,0x48484f,0x333338] :
            [0xd6d5ce,0xb6b6b5,0xa0a0a4,0x818189], [0,0.17,0.72,1])
        c.setLineWidth(1.6)
        c.addPath(body)
        c.replacePathWithStrokedPath()
        c.clip()
        ramp(c, rect, night ? [0x97979d,0x28282f] : [0xf3f0df,0x6f6f79])
        c.restoreGState()

        for (index, fill) in [0xfbf5db,0xcac6ba,0x46444a].enumerated() {
            let dot = CGRect(x: -29 + CGFloat(index) * 6.5, y: -2.1, width: 4.2, height: 4.2)
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: 0.8), blur: index == 0 ? 4 : 1,
                        color: color(index == 0 ? 0xfff4c2 : 0xffffff, 0.55).cgColor)
            c.setFillColor(color(UInt32(fill)).cgColor)
            c.fillEllipse(in: dot)
            c.restoreGState()
        }
    }

    private func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16)/255, green: CGFloat((rgb >> 8) & 255)/255,
                blue: CGFloat(rgb & 255)/255, alpha: alpha)
    }

    private func gradient(_ colors: [NSColor], _ stops: [CGFloat]? = nil) -> CGGradient {
        CGGradient(colorsSpace: Self.space, colors: colors.map(\.cgColor) as CFArray, locations: stops)!
    }

    private func ramp(_ c: CGContext, _ rect: CGRect, _ colors: [UInt32],
                      _ stops: [CGFloat]? = nil, horizontal: Bool = false) {
        c.saveGState()
        c.clip(to: rect)
        let end = horizontal ? CGPoint(x: rect.maxX, y: rect.minY) : CGPoint(x: rect.minX, y: rect.maxY)
        c.drawLinearGradient(gradient(colors.map { color($0) }, stops), start: rect.origin, end: end, options: [])
        c.restoreGState()
    }
}
