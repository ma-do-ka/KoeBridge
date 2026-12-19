import Foundation
import Testing
import KoeBridgeCore

struct PopoverDismissalPolicyTests {
    private let button = NSRect(x: 1000, y: 880, width: 40, height: 24)
    private let popover = NSRect(x: 900, y: 500, width: 320, height: 380)
    private let hover = NSRect(x: 534, y: 500, width: 360, height: 360)
    private let outside = NSPoint(x: 100, y: 100)

    // NOTE: in this target (Swift 5 language mode), a mutating call inside
    // `#expect(...)` does not compile, so every `evaluate` result is bound to
    // a local first. Verified by CI bisection probes #219 (pass) / #220
    // (fail) on 2026-12-19.

    @Test func freshPressOutsideEveryRegionCloses() {
        var policy = PopoverDismissalPolicy()
        let closes = policy.evaluate(pointer: outside, mousePressed: true,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(closes)
    }

    @Test func freshPressInsidePopoverStaysOpen() {
        var policy = PopoverDismissalPolicy()
        let closes = policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!closes)
    }

    @Test func freshPressOnStatusButtonStaysOpen() {
        var policy = PopoverDismissalPolicy()
        let closes = policy.evaluate(pointer: NSPoint(x: 1010, y: 890), mousePressed: true,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!closes)
    }

    @Test func freshPressInsideVisibleHoverPanelStaysOpen() {
        var policy = PopoverDismissalPolicy()
        let closes = policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: true,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!closes)
    }

    @Test func pressBeganInsideThenDraggedOutsideStaysOpenUntilRelease() {
        var policy = PopoverDismissalPolicy()
        let began = policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                                    buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!began)
        let dragged = policy.evaluate(pointer: outside, mousePressed: true,
                                      buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!dragged)
        let released = policy.evaluate(pointer: outside, mousePressed: false,
                                       buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!released)
        #expect(!policy.pressInProgress)
        let next = policy.evaluate(pointer: outside, mousePressed: true,
                                   buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(next)
    }

    @Test func pointerMovementWithoutPressNeverCloses() {
        var policy = PopoverDismissalPolicy()
        let moved = policy.evaluate(pointer: outside, mousePressed: false,
                                    buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!moved)
        #expect(!policy.pressInProgress)
    }

    @Test func freshPressOutsideClosesWhenFramesAreMissing() {
        var policy = PopoverDismissalPolicy()
        let closes = policy.evaluate(pointer: outside, mousePressed: true,
                                     buttonRect: nil, popoverFrame: nil, hoverPanelFrame: nil)
        #expect(closes)
    }

    @Test func hiddenHoverPanelFrameDoesNotRetain() {
        var policy = PopoverDismissalPolicy()
        let closes = policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: true,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil)
        #expect(closes)
    }

    @Test func heldPressOutsideFiresOnlyOnce() {
        var policy = PopoverDismissalPolicy()
        let first = policy.evaluate(pointer: outside, mousePressed: true,
                                    buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(first)
        let stillHeld = policy.evaluate(pointer: outside, mousePressed: true,
                                        buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!stillHeld)
    }

    @Test func staticCloseCheckMatchesFreshPress() {
        #expect(PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: outside, buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: NSPoint(x: 600, y: 600), buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    /// Mock trace of the 2026-12-19 incident: the pointer wanders over the
    /// menu bar without a press (no close), then a press lands on another
    /// status item — outside every region — and closes exactly once.
    @Test func incidentReplayTraceClosesOnceAtFirstOutsidePress() {
        var policy = PopoverDismissalPolicy()
        let menuBar = NSPoint(x: 700, y: 892)
        let drift1 = policy.evaluate(pointer: menuBar, mousePressed: false,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil)
        #expect(!drift1)
        let drift2 = policy.evaluate(pointer: NSPoint(x: 760, y: 892), mousePressed: false,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil)
        #expect(!drift2)
        let press = policy.evaluate(pointer: NSPoint(x: 820, y: 892), mousePressed: true,
                                    buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil)
        #expect(press)
        let stillHeld = policy.evaluate(pointer: NSPoint(x: 820, y: 892), mousePressed: true,
                                        buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil)
        #expect(!stillHeld)
    }

    /// Mock trace of legitimate use: open the popover, hover the history
    /// panel, press its buttons, move into the popover — never closes.
    @Test func legitimateUseTraceNeverCloses() {
        var policy = PopoverDismissalPolicy()
        let hoverPoint = NSPoint(x: 700, y: 700)
        let hoverMove = policy.evaluate(pointer: hoverPoint, mousePressed: false,
                                        buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!hoverMove)
        let panelPress = policy.evaluate(pointer: hoverPoint, mousePressed: true,
                                         buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!panelPress)
        let panelRelease = policy.evaluate(pointer: hoverPoint, mousePressed: false,
                                           buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!panelRelease)
        let popoverPress = policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                                           buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil)
        #expect(!popoverPress)
    }

    /// Sampling limit of the 0.1s watchdog, pinned on purpose: a press that
    /// starts and ends between two ticks is never observed and cannot close
    /// the popover. (A press the user can act on lasts far longer.)
    @Test func pressShorterThanTheTickIntervalIsNotObserved() {
        var policy = PopoverDismissalPolicy()
        let before = policy.evaluate(pointer: outside, mousePressed: false,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!before)
        let after = policy.evaluate(pointer: outside, mousePressed: false,
                                    buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!after)
        #expect(!policy.pressInProgress)
    }

    @Test func resetClearsLatchedPress() {
        var policy = PopoverDismissalPolicy()
        let began = policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                                    buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!began)
        #expect(policy.pressInProgress)
        policy.reset()
        #expect(!policy.pressInProgress)
        let next = policy.evaluate(pointer: outside, mousePressed: true,
                                   buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(next)
    }

    /// A press where the hover panel WILL appear is still outside while the
    /// panel is hidden (hoverPanelFrame == nil), so it closes.
    @Test func pressAtPanelLocationBeforePanelAppearsCloses() {
        var policy = PopoverDismissalPolicy()
        let closes = policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: true,
                                     buttonRect: button, popoverFrame: popover, hoverPanelFrame: nil)
        #expect(closes)
    }

    /// Regression for CHECK r1 I-01: the press begins inside the visible
    /// hover panel and is dragged outside BEFORE the watchdog's first
    /// observing tick. The monitor saw the press begin inside and noted
    /// it, so the watchdog — whose first observation is already outside —
    /// must not close.
    @Test func monitorNotedInsidePressDraggedOutBeforeFirstTickStaysOpen() {
        var policy = PopoverDismissalPolicy()
        policy.notePressBeganInside()
        let firstTick = policy.evaluate(pointer: outside, mousePressed: true,
                                        buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!firstTick)
        let stillHeld = policy.evaluate(pointer: outside, mousePressed: true,
                                        buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!stillHeld)
        let released = policy.evaluate(pointer: outside, mousePressed: false,
                                       buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!released)
        #expect(!policy.pressInProgress)
        let next = policy.evaluate(pointer: outside, mousePressed: true,
                                   buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(next)
    }

    /// The monitor note latches only the current press: once the press is
    /// released, the watchdog judges the next press by its own first
    /// observation again.
    @Test func monitorNoteDoesNotProtectLaterOutsidePress() {
        var policy = PopoverDismissalPolicy()
        policy.notePressBeganInside()
        let released = policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: false,
                                       buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!released)
        let next = policy.evaluate(pointer: outside, mousePressed: true,
                                   buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(next)
    }

    /// Regression for CHECK r2 I-01 (forward direction): the press begins
    /// inside the hover panel, but by the time the monitor handler runs,
    /// the pointer has already moved outside. Judged by the event's own
    /// location the press is inside-started: no close, the press is
    /// noted, and the watchdog does not close it while held. Judged by
    /// the current location (the pre-r3 wiring) it would have closed.
    @Test func monitorJudgesByEventLocationWhenPointerMovedOutsideBeforeHandling() {
        let eventLocation = NSPoint(x: 600, y: 600)
        var policy = PopoverDismissalPolicy()
        let closesAtEventLocation = PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: eventLocation, buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!closesAtEventLocation)
        let closesAtCurrentLocation = PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: outside, buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(closesAtCurrentLocation)
        policy.notePressBeganInside()
        let tick = policy.evaluate(pointer: outside, mousePressed: true,
                                   buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!tick)
    }

    /// Regression for CHECK r2 I-01 (reverse direction): the press begins
    /// outside, but the handler runs while the pointer is inside a
    /// keep-open region. Judged by the event's own location the press
    /// closes and no inside note is recorded, so the watchdog is not
    /// suppressed by this press. Judged by the current location (the
    /// pre-r3 wiring) it would not have closed and would have noted the
    /// press as inside-started.
    @Test func monitorJudgesByEventLocationWhenPointerMovedInsideBeforeHandling() {
        let currentLocation = NSPoint(x: 600, y: 600)
        var policy = PopoverDismissalPolicy()
        let closesAtEventLocation = PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: outside, buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(closesAtEventLocation)
        let closesAtCurrentLocation = PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: currentLocation, buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(!closesAtCurrentLocation)
        let tick = policy.evaluate(pointer: outside, mousePressed: true,
                                   buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover)
        #expect(tick)
    }
}
