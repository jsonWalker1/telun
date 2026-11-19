// Draws the Telun app icon (the Thread mark, design/telun-brand-study/v2-seam/assets/seam.js `icon`)
// into macos/Resources/AppIcon.iconset at every size the app bundle uses.
// Usage (from macos/): swift make-telun-icon.swift
import AppKit

let filament = CGColor(srgbRed: 0xF1 / 255, green: 0xEC / 255, blue: 0xE2 / 255, alpha: 1)
let top = CGColor(srgbRed: 0x16 / 255, green: 0x18 / 255, blue: 0x1E / 255, alpha: 1)
let bottom = CGColor(srgbRed: 0x07 / 255, green: 0x08 / 255, blue: 0x0B / 255, alpha: 1)

/// The Thread: two points joined by a line that dips through a notch, in a `k`-sized box (y down).
func threadPath(k: CGFloat) -> CGPath {
    let r = k / 9, y = k / 2, x1 = r + 1, x2 = k - r - 1
    let p = CGMutablePath()
    p.move(to: CGPoint(x: x1, y: y))
    p.addLine(to: CGPoint(x: k * 0.375, y: y))
    p.addQuadCurve(to: CGPoint(x: k * 0.4, y: y + k * 0.025), control: CGPoint(x: k * 0.4, y: y))
    p.addLine(to: CGPoint(x: k * 0.4, y: y + k * 0.1))
    p.addQuadCurve(to: CGPoint(x: k * 0.43, y: y + k * 0.13), control: CGPoint(x: k * 0.4, y: y + k * 0.13))
    p.addLine(to: CGPoint(x: k * 0.57, y: y + k * 0.13))
    p.addQuadCurve(to: CGPoint(x: k * 0.6, y: y + k * 0.1), control: CGPoint(x: k * 0.6, y: y + k * 0.13))
    p.addLine(to: CGPoint(x: k * 0.6, y: y + k * 0.025))
    p.addQuadCurve(to: CGPoint(x: k * 0.625, y: y), control: CGPoint(x: k * 0.6, y: y))
    p.addLine(to: CGPoint(x: x2, y: y))
    return p
}

func render(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // y down, like the SVG.
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)

    // macOS icon grid: an 824/1024 body centred, continuous-ish corners (Apple's 22.37 % radius).
    let body = size * 824 / 1024
    let inset = (size - body) / 2
    let rect = CGRect(x: inset, y: inset, width: body, height: body)
    let shape = CGPath(roundedRect: rect, cornerWidth: body * 0.2237, cornerHeight: body * 0.2237, transform: nil)
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
    ctx.restoreGState()
    // Hairline edge, as in the study (white at 10 %).
    ctx.addPath(shape)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.1))
    ctx.setLineWidth(max(1, size / 512))
    ctx.strokePath()

    // The mark: 76 % of the body, offset like the study (12 % / 10 %).
    let k = body * 0.76
    ctx.translateBy(x: inset + body * 0.12, y: inset + body * 0.10)
    let line = threadPath(k: k)
    ctx.addPath(line)
    ctx.setStrokeColor(filament)
    ctx.setLineWidth(max(1.2, body / 34))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    let r = k / 9
    ctx.setFillColor(filament)
    for x in [r + 1, k - r - 1] {
        ctx.fillEllipse(in: CGRect(x: x - r, y: k / 2 - r, width: r * 2, height: r * 2))
    }

    let image = ctx.makeImage()!
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

let output = URL(fileURLWithPath: "Resources/AppIcon.iconset", isDirectory: true)
for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try! render(pixels: points * scale).write(to: output.appendingPathComponent(name))
    }
}
print("wrote", output.path)
