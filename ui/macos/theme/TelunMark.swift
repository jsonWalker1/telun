import AppKit

/// The Thread mark (design/telun-brand-study/v2-seam/assets/seam.js `mark`): two points joined by a
/// line that dips through a notch. Drawn in code so the menu bar gets a crisp template image.
enum TelunMark {
    enum Mode { case connected, off }

    static func path(in k: CGFloat) -> CGPath {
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

    /// A template image for the menu bar (the system tints it). `off`: dashed line, hollow second point.
    static func menuBarImage(_ mode: Mode, points: CGFloat = 20) -> NSImage {
        let image = NSImage(size: NSSize(width: points, height: points), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let k = rect.width
            let r = k / 9
            let width = max(1.4, k / 11)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if mode == .off { ctx.setLineDash(phase: 0, lengths: [k * 0.16, k * 0.1]) }
            ctx.addPath(path(in: k))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.fillEllipse(in: CGRect(x: 1, y: k / 2 - r, width: r * 2, height: r * 2))
            let second = CGRect(x: k - 2 * r - 1, y: k / 2 - r, width: r * 2, height: r * 2)
            if mode == .off {
                ctx.strokeEllipse(in: second.insetBy(dx: width / 2, dy: width / 2))
            } else {
                ctx.fillEllipse(in: second)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
