import Foundation
import Testing
@testable import KoeBridgeCore

struct PopoverDismissalPolicyTests {
    private let button = NSRect(x: 1000, y: 880, width: 40, height: 24)
    private let popover = NSRect(x: 900, y: 500, width: 320, height: 380)
    private let hover = NSRect(x: 534, y: 500, width: 360, height: 360)
    private let outside = NSPoint(x: 100, y: 100)

    @Test func freshPressOutsideEveryRegionCloses() {
        var policy = PopoverDismissalPolicy()
        #expect(policy.evaluate(pointer: outside, mousePressed: true,
                                buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    @Test func freshPressInsidePopoverStaysOpen() {
        var policy = PopoverDismissalPolicy()
        #expect(!policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    @Test func freshPressOnStatusButtonStaysOpen() {
        var policy = PopoverDismissalPolicy()
        #expect(!policy.evaluate(pointer: NSPoint(x: 1010, y: 890), mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    @Test func freshPressInsideVisibleHoverPanelStaysOpen() {
        var policy = PopoverDismissalPolicy()
        #expect(!policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    @Test func pressAtHoverPanelLocationClosesWhenPanelHidden() {
        var policy = PopoverDismissalPolicy()
        #expect(policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: true,
                                buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
    }

    @Test func pressBeganInsideThenDraggedOutsideStaysOpenUntilRelease() {
        var policy = PopoverDismissalPolicy()
        #expect(!policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!policy.evaluate(pointer: outside, mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!policy.evaluate(pointer: outside, mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(policy.evaluate(pointer: outside, mousePressed: true,
                                buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    @Test func pointerMovementWithoutPressNeverCloses() {
        var policy = PopoverDismissalPolicy()
        for _ in 0..<5 {
            #expect(!policy.evaluate(pointer: outside, mousePressed: false,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        }
        #expect(policy.evaluate(pointer: outside, mousePressed: true,
                                buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    @Test func freshPressOutsideClosesWhenPopoverFrameMissing() {
        var policy = PopoverDismissalPolicy()
        #expect(policy.evaluate(pointer: outside, mousePressed: true,
                                buttonRect: button, popoverFrame: nil, hoverPanelFrame: nil))
    }

    @Test func heldPressOutsideFiresOnlyOnce() {
        var policy = PopoverDismissalPolicy()
        #expect(policy.evaluate(pointer: outside, mousePressed: true,
                                buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!policy.evaluate(pointer: outside, mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    @Test func mouseDownCheckMatchesRegions() {
        #expect(PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: outside, buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: NSPoint(x: 1010, y: 890), buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: NSPoint(x: 1000, y: 600), buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: NSPoint(x: 600, y: 600), buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: NSPoint(x: 600, y: 600), buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
    }

    /// Mock trace of the 2026-12-19 incident: the pointer wanders over the
    /// menu bar without a press (no close), then a press lands on another
    /// status item — outside every region — and closes exactly once.
    @Test func incidentReplayTraceClosesOnceAtFirstOutsidePress() {
        var policy = PopoverDismissalPolicy()
        let menuBar = NSPoint(x: 700, y: 892)
        #expect(!policy.evaluate(pointer: menuBar, mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
        #expect(!policy.evaluate(pointer: NSPoint(x: 760, y: 892), mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
        #expect(policy.evaluate(pointer: menuBar, mousePressed: true,
                                buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
        #expect(!policy.evaluate(pointer: menuBar, mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
        #expect(!policy.evaluate(pointer: menuBar, mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
    }

    /// Mock trace of legitimate use: clicks inside the popover, a press on
    /// the visible hover panel's buttons, a drag that starts inside and
    /// ends outside, and a press on the status button never close.
    @Test func legitimateUseTraceNeverCloses() {
        var policy = PopoverDismissalPolicy()
        #expect(!policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
        #expect(!policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
        #expect(!policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!policy.evaluate(pointer: outside, mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!policy.evaluate(pointer: outside, mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!policy.evaluate(pointer: NSPoint(x: 1010, y: 890), mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
        #expect(!policy.evaluate(pointer: NSPoint(x: 1010, y: 890), mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
    }

    /// Sampling limit, pinned: a press that starts and ends entirely
    /// between two watchdog ticks is never observed, so the watchdog does
    /// not close. The event monitors remain the primary path for real
    /// clicks; this documents the watchdog's resolution.
    @Test func pressShorterThanTheTickIntervalIsNotObserved() {
        var policy = PopoverDismissalPolicy()
        #expect(!policy.evaluate(pointer: outside, mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!policy.evaluate(pointer: outside, mousePressed: false,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    /// reset() (popover re-show / monitor teardown) clears a latched press:
    /// a still-held press is then treated as a fresh press.
    @Test func resetClearsLatchedPress() {
        var policy = PopoverDismissalPolicy()
        #expect(!policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                                 buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        policy.reset()
        #expect(policy.evaluate(pointer: outside, mousePressed: true,
                                buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    /// A press that begins where the hover panel will appear, but before
    /// the panel is visible (frame nil), is an outside press and closes:
    /// only a *visible* panel is a keep-open region.
    @Test func pressAtPanelLocationBeforePanelAppearsCloses() {
        var policy = PopoverDismissalPolicy()
        #expect(policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: true,
                                buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil))
    }
}
