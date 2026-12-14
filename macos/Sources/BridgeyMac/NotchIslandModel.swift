import CoreGraphics
import Foundation

/// Notch island (docs/reskin.md §4.1): the pure parts — geometry, state priority, sizes, springs and
/// the outline. The window lives in NotchIsland.swift.

/// The hardware notch of one screen, measured at runtime (never per model).
struct NotchGeometry: Equatable {
    /// Notch width and height in points; `centerX` in screen coordinates.
    let width: CGFloat
    let height: CGFloat
    let centerX: CGFloat
    /// A display without a notch: the island rests as a small drop at the top centre (user idea,
    /// 2026-11-20) and grows from there; `width` is then only the reference the sizes scale from.
    var isVirtual = false

    /// The reference width on a display without a notch (a 14" MacBook Pro's notch).
    static let virtualReferenceWidth: CGFloat = 186

    /// On a display without a notch: centred under the top edge, as tall as its menu bar.
    static func virtual(screenFrame: CGRect, visibleFrame: CGRect) -> NotchGeometry {
        let menuBar = screenFrame.maxY - visibleFrame.maxY
        return NotchGeometry(width: virtualReferenceWidth, height: menuBar > 12 ? menuBar : 24,
                             centerX: screenFrame.midX, isVirtual: true)
    }

    /// The resting shape: the hardware notch itself, or on a virtual notch a small drop (≈ 1 cm)
    /// hanging from the top edge; hover grows it a little.
    func rest(hover: Bool) -> (width: CGFloat, height: CGFloat, radius: CGFloat) {
        guard isVirtual else {
            let spec = (hover ? NotchState.hover : NotchState.idle).spec
            return (spec.width * width, spec.height * height, spec.radius * height)
        }
        let h = min(height, hover ? 24 : 20)
        return (hover ? 52 : 40, h, h / 2)
    }

    /// The notch is what the two unobscured top areas leave between them; its depth is the top safe
    /// area inset. Nil on a screen without a notch.
    static func make(screenFrame: CGRect, topLeftArea: CGRect?, topRightArea: CGRect?, topInset: CGFloat) -> NotchGeometry? {
        guard topInset > 0, let left = topLeftArea, let right = topRightArea else { return nil }
        let width = screenFrame.width - left.width - right.width
        guard width > 40, width < screenFrame.width / 2 else { return nil }
        return NotchGeometry(width: width, height: topInset, centerX: screenFrame.minX + left.width + width / 2)
    }
}

enum NotchState: Equatable {
    case idle, hover
    case arrive, clipboard, message, transfer, sent, ended
    case media
    /// PROD-10: a message in the notch stack not seen in the overview yet (a dot beside the camera).
    case unread
    /// TLS-30: a device said it forgot this Mac (its name and an orange dot until it is paired again or forgotten).
    case attention
    case ringing, call, callExpanded
    case dropReady, drop
    case overview

    /// Size relative to the measured notch (v3 study, prototype px / its 157×27 notch): width and
    /// height as multiples of the notch, corner radius as a multiple of the notch height.
    var spec: (width: CGFloat, height: CGFloat, radius: CGFloat) {
        switch self {
        case .idle: (1.000, 1.000, 0.333)
        case .hover: (1.051, 1.074, 0.370)
        // Wider than the study: names and file names must fit at 13 pt without "…".
        case .arrive: (2.600, 1, 0.370)
        case .clipboard: (2.500, 1, 0.370)
        case .message: (2.700, 1, 0.370)
        case .media: (2.700, 1, 0.370)
        case .unread: (1.300, 1, 0.370)
        case .attention: (2.700, 1, 0.370)
        case .transfer: (2.500, 1, 0.370)
        // Wider than the study: "Call ended" / "Missed call" and a name must fit.
        case .ended: (2.600, 1, 0.370)
        case .sent: (2.300, 1, 0.370)
        // Wider than the study (2.675): the 52 pt Decline / Accept hit strips (ux-designer variant A)
        // must leave room for the caller and the device name.
        // UX 2026-11-26: room for a whole number ("+420 777 123 456") beside the hit strips.
        case .ringing: (3.200, 1, 0.407)
        case .call: (1.917, 1, 0.370)
        // A file drag reaching the top edge opens Mission Control, so the drop target grows down
        // (≈ 80–100 pt): the file is let go below the menu bar, never at the edge.
        case .dropReady: (2.200, 2.600, 0.800)
        case .drop: (2.548, 3.000, 0.900)
        // Upper bound only (ux 2026-11-20: + Recently Received + Notifications); content sets the height.
        // + the inline file preview (260 pt + caption); still only an upper bound.
        case .overview: (3.567, 21.000, 0.963)
        case .callExpanded: (2.994, 4.889, 0.889)
        }
    }

    /// Only the overview and the expanded call grow down; everything else keeps notch height.
    var isExpanded: Bool { self == .overview || self == .callExpanded || self == .dropReady || self == .drop }

    static let largest: [NotchState] = [.overview, .callExpanded, .ringing]
}

enum NotchTransient: Equatable {
    case arrive, clipboard, message, transfer, sent, ended
    /// A file arrived: long enough to grab its icon and drag it out (ux 2026-11-20).
    case received

    /// How long it stays (v3 study): 2.4 s, "Sent" and "Call ended" 1.6 s. Clipboard stays a minute
    /// (user, 2026-11-19): it says what is waiting on the clipboard, until something else is copied.
    var duration: TimeInterval {
        switch self {
        case .clipboard: 60
        case .sent, .ended: 1.6
        case .received: 4
        default: 2.4
        }
    }

    var state: NotchState {
        switch self {
        case .arrive: .arrive
        case .clipboard: .clipboard
        case .message: .message
        case .transfer: .transfer
        case .sent, .received: .sent
        case .ended: .ended
        }
    }
}

/// What the island could show right now; `resolve` picks the one it does show.
struct NotchInputs: Equatable {
    enum Call: Equatable { case none, ringing, active }
    enum Drag: Equatable { case none, ready, over }

    var call: Call = .none
    var callExpanded = false
    var drag: Drag = .none
    var overviewOpen = false
    var transient: NotchTransient?
    /// A file transfer is running: shown when no timed transient is.
    var transferring = false
    var mediaPlaying = false
    var unread = false
    /// TLS-30: a device said it forgot this Mac.
    var attention = false
    var hovering = false

    /// ringing > drop target > overview > active call > transients > media > idle. A drag never
    /// replaces ringing; a transient never hides a call or an open overview (it waits).
    /// UX 2026-11-26: during an active call the notch stays usable - a file can be dropped and the
    /// overview opens (with the call as its first section); the call comes back when they close.
    var resolve: NotchState {
        if call == .ringing { return .ringing }
        switch drag {
        case .over: return .drop
        case .ready: return .dropReady
        case .none: break
        }
        if overviewOpen { return .overview }
        if call == .active { return callExpanded ? .callExpanded : .call }
        if let transient { return transient.state }
        if transferring { return .transfer }
        if mediaPlaying { return .media }
        if attention { return .attention }
        if unread { return .unread }
        return hovering ? .hover : .idle
    }
}

/// One axis of the shape (width, height or radius): a damped spring, integrated in small steps.
struct NotchSpring: Equatable {
    var value: CGFloat
    var velocity: CGFloat = 0
    var stiffness: CGFloat
    var damping: CGFloat

    /// v3 study: width k300/c26, height k260/c27 (settles a little later, the notch "flows" down),
    /// radius k300/c30. Reduce Motion: critically damped, no overshoot.
    static func width(_ value: CGFloat, reduceMotion: Bool) -> NotchSpring { make(value, 300, 26, reduceMotion) }
    static func height(_ value: CGFloat, reduceMotion: Bool) -> NotchSpring { make(value, 260, 27, reduceMotion) }
    static func radius(_ value: CGFloat, reduceMotion: Bool) -> NotchSpring { make(value, 300, 30, reduceMotion) }

    private static func make(_ value: CGFloat, _ k: CGFloat, _ c: CGFloat, _ reduceMotion: Bool) -> NotchSpring {
        reduceMotion ? NotchSpring(value: value, stiffness: 900, damping: 60) : NotchSpring(value: value, stiffness: k, damping: c)
    }

    mutating func step(toward goal: CGFloat, dt: TimeInterval) {
        let steps = 4
        let h = CGFloat(min(dt, 0.05)) / CGFloat(steps)
        for _ in 0..<steps {
            let acceleration = -stiffness * (value - goal) - damping * velocity
            velocity += acceleration * h
            value += velocity * h
        }
    }

    func isSettled(at goal: CGFloat) -> Bool { abs(value - goal) < 0.05 && abs(velocity) < 0.05 }
}

enum NotchOutline {
    /// The concave fillet where the shape meets the bezel. Zero at notch width, so the idle shape
    /// hides exactly behind the hardware; it grows as the shape widens.
    static let maxFillet: CGFloat = 6

    static func fillet(width: CGFloat, height: CGFloat, notchWidth: CGFloat) -> CGFloat {
        max(0, min(maxFillet, height / 2, (width - notchWidth) / 2))
    }

    /// One closed path in a y-down space whose top edge is the screen edge: concave top fillets,
    /// straight sides, bottom corners of `radius`. `centerX` is the notch centre.
    static func path(width: CGFloat, height: CGFloat, radius: CGFloat, fillet f: CGFloat, centerX: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let w = max(width, 0), h = max(height, 0)
        guard h >= 0.5 else { return path }
        let r = max(0, min(radius, h - f, w / 2))
        let k: CGFloat = 0.5523
        let ox = centerX - w / 2 - f
        let right = ox + w + f
        let left = ox + f
        path.move(to: CGPoint(x: ox, y: 0))
        path.addLine(to: CGPoint(x: ox + w + 2 * f, y: 0))
        path.addCurve(to: CGPoint(x: right, y: f),
                      control1: CGPoint(x: right + f * (1 - k), y: 0), control2: CGPoint(x: right, y: f * (1 - k)))
        path.addLine(to: CGPoint(x: right, y: h - r))
        path.addCurve(to: CGPoint(x: right - r, y: h),
                      control1: CGPoint(x: right, y: h - r + r * k), control2: CGPoint(x: right - r + r * k, y: h))
        path.addLine(to: CGPoint(x: left + r, y: h))
        path.addCurve(to: CGPoint(x: left, y: h - r),
                      control1: CGPoint(x: left + r - r * k, y: h), control2: CGPoint(x: left, y: h - r + r * k))
        path.addLine(to: CGPoint(x: left, y: f))
        path.addCurve(to: CGPoint(x: ox, y: 0),
                      control1: CGPoint(x: left, y: f * (1 - k)), control2: CGPoint(x: ox + f * (1 - k), y: 0))
        path.closeSubpath()
        return path
    }
}
