import XCTest
@testable import BridgeyMac

/// Reskin N0: notch geometry, the state priority, sizes, springs and the outline.
final class NotchIslandModelTests: XCTestCase {
    // 14" MacBook Pro: 1512 pt wide, notch ≈ 186×32.
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testTheNotchIsWhatTheTwoTopAreasLeaveBetweenThem() throws {
        let notch = try XCTUnwrap(NotchGeometry.make(
            screenFrame: screen,
            topLeftArea: CGRect(x: 0, y: 950, width: 663, height: 32),
            topRightArea: CGRect(x: 849, y: 950, width: 663, height: 32),
            topInset: 32))
        XCTAssertEqual(notch.width, 186)
        XCTAssertEqual(notch.height, 32)
        XCTAssertEqual(notch.centerX, 756)
    }

    func testAScreenWithoutANotchHasNoIsland() {
        XCTAssertNil(NotchGeometry.make(screenFrame: screen, topLeftArea: nil, topRightArea: nil, topInset: 0))
        XCTAssertNil(NotchGeometry.make(screenFrame: screen, topLeftArea: CGRect(x: 0, y: 0, width: 756, height: 24),
                                        topRightArea: CGRect(x: 756, y: 0, width: 756, height: 24), topInset: 24))
        // An external display on the left still measures from its own origin.
        let external = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(NotchGeometry.make(screenFrame: external, topLeftArea: CGRect(x: 0, y: 0, width: 860, height: 30),
                                          topRightArea: CGRect(x: 0, y: 0, width: 860, height: 30), topInset: 30)?.centerX, -960)
    }

    func testADisplayWithoutANotchGetsAVirtualOneUnderItsMenuBar() {
        // A 2560×1440 monitor left of the MacBook, menu bar 25 pt.
        let frame = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
        let visible = CGRect(x: -2560, y: 0, width: 2560, height: 1415)
        let notch = NotchGeometry.virtual(screenFrame: frame, visibleFrame: visible)
        XCTAssertTrue(notch.isVirtual)
        XCTAssertEqual(notch.centerX, -1280)
        XCTAssertEqual(notch.height, 25)
        XCTAssertEqual(notch.width, NotchGeometry.virtualReferenceWidth, "sizes scale like a 14\" notch")
        // An auto-hidden menu bar still gets a sensible height.
        XCTAssertEqual(NotchGeometry.virtual(screenFrame: frame, visibleFrame: frame).height, 24)
    }

    func testTheVirtualNotchRestsAsASmallDropAndTheRealOneAsTheHardware() {
        let virtual = NotchGeometry(width: 186, height: 25, centerX: 0, isVirtual: true)
        let drop = virtual.rest(hover: false)
        XCTAssertEqual(drop.width, 40)
        XCTAssertEqual(drop.height, 20)
        XCTAssertEqual(drop.radius, 10, "a pill: fully round ends")
        XCTAssertGreaterThan(virtual.rest(hover: true).width, drop.width)
        let real = NotchGeometry(width: 186, height: 32, centerX: 0)
        XCTAssertEqual(real.rest(hover: false).width, 186)
        XCTAssertEqual(NotchOutline.fillet(width: drop.width, height: drop.height, notchWidth: virtual.width), 0,
                       "no bezel fillets on the drop")
    }

    func testRingingWinsOverEverythingAndADragNeverReplacesIt() {
        var inputs = NotchInputs(call: .ringing, drag: .over, overviewOpen: true, transient: .clipboard, mediaPlaying: true, hovering: true)
        XCTAssertEqual(inputs.resolve, .ringing)
        // UX 2026-11-26: an active call no longer locks the notch - a drag and the overview win over it.
        inputs.call = .active
        XCTAssertEqual(inputs.resolve, .drop)
        inputs.drag = .none
        XCTAssertEqual(inputs.resolve, .overview)
        inputs.overviewOpen = false
        XCTAssertEqual(inputs.resolve, .call, "the call comes back; a transient still waits")
        inputs.callExpanded = true
        XCTAssertEqual(inputs.resolve, .callExpanded)
    }

    func testDropThenOverviewThenTransientThenMediaThenIdle() {
        var inputs = NotchInputs(drag: .ready, overviewOpen: true, transient: .arrive, mediaPlaying: true, hovering: true)
        XCTAssertEqual(inputs.resolve, .dropReady)
        inputs.drag = .over
        XCTAssertEqual(inputs.resolve, .drop)
        inputs.drag = .none
        XCTAssertEqual(inputs.resolve, .overview, "a transient never closes an open overview")
        inputs.overviewOpen = false
        XCTAssertEqual(inputs.resolve, .arrive)
        inputs.transient = nil
        XCTAssertEqual(inputs.resolve, .media)
        inputs.mediaPlaying = false
        XCTAssertEqual(inputs.resolve, .hover)
        inputs.hovering = false
        XCTAssertEqual(inputs.resolve, .idle)
    }

    func testCompactStatesKeepNotchHeightAndOnlyExpandedOnesGrowDown() {
        let all: [NotchState] = [.idle, .arrive, .clipboard, .transfer, .sent, .ended, .media, .ringing, .call]
        for state in all { XCTAssertEqual(state.spec.height, 1, "\(state)"); XCTAssertFalse(state.isExpanded) }
        XCTAssertTrue(NotchState.overview.isExpanded)
        XCTAssertTrue(NotchState.callExpanded.isExpanded)
        XCTAssertGreaterThan(NotchState.dropReady.spec.height, 2, "the drop target hangs below the menu bar: the top edge opens Mission Control")
        // In points on a 14" notch (186 wide): the study's ≈ 662 overview and ≈ 496 ringing.
        XCTAssertEqual(NotchState.overview.spec.width * 186, 663, accuracy: 2)
        XCTAssertEqual(NotchState.ringing.spec.width * 186, 595, accuracy: 2, "room for the hit strips and a whole number (UX 2026-11-26)")
        XCTAssertEqual(NotchState.overview.spec.height * 32, 672, accuracy: 2, "upper bound with the file preview open")
    }

    func testSpringsSettleOnTheGoalAndReduceMotionDoesNotOvershoot() {
        var spring = NotchSpring.width(186, reduceMotion: false)
        var peak: CGFloat = 0
        for _ in 0..<240 { spring.step(toward: 663, dt: 1.0 / 120); peak = max(peak, spring.value) }
        XCTAssertTrue(spring.isSettled(at: 663))
        XCTAssertGreaterThan(peak, 663, "a light overshoot, as in the study")

        var calm = NotchSpring.width(186, reduceMotion: true)
        var calmPeak: CGFloat = 0
        for _ in 0..<240 { calm.step(toward: 663, dt: 1.0 / 120); calmPeak = max(calmPeak, calm.value) }
        XCTAssertLessThanOrEqual(calmPeak, 663.5)
        XCTAssertTrue(calm.isSettled(at: 663))
    }

    func testTheIdleShapeHidesBehindTheHardwareAndTheFilletGrowsWithWidth() {
        XCTAssertEqual(NotchOutline.fillet(width: 186, height: 32, notchWidth: 186), 0)
        XCTAssertEqual(NotchOutline.fillet(width: 190, height: 32, notchWidth: 186), 2)
        XCTAssertEqual(NotchOutline.fillet(width: 663, height: 244, notchWidth: 186), NotchOutline.maxFillet)

        let path = NotchOutline.path(width: 186, height: 32, radius: 11, fillet: 0, centerX: 400)
        XCTAssertEqual(path.boundingBox.minX, 307, accuracy: 0.5)
        XCTAssertEqual(path.boundingBox.maxX, 493, accuracy: 0.5)
        XCTAssertEqual(path.boundingBox.maxY, 32, accuracy: 0.5)
        XCTAssertTrue(path.contains(CGPoint(x: 400, y: 16)))
        XCTAssertFalse(path.contains(CGPoint(x: 400, y: 40)), "clicks below the shape pass through")
        XCTAssertFalse(path.contains(CGPoint(x: 300, y: 5)), "clicks beside the shape pass through")
    }
}
