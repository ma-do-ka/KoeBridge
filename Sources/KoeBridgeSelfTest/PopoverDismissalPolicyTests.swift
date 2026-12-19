import Foundation
import KoeBridgeCore

struct PopoverDismissalPolicyTests {
    private let button = NSRect(x: 1000, y: 880, width: 40, height: 24)
    private let popover = NSRect(x: 900, y: 500, width: 320, height: 380)
    private let hover = NSRect(x: 534, y: 500, width: 360, height: 360)
    private let outside = NSPoint(x: 100, y: 100)

    func freshPressOutsideEveryRegionCloses() {
        var policy = PopoverDismissalPolicy()
        check(policy.evaluate(pointer: outside, mousePressed: true,
                              buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    func freshPressInsidePopoverStaysOpen() {
        var policy = PopoverDismissalPolicy()
        check(!policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    func freshPressInsideVisibleHoverPanelStaysOpen() {
        var policy = PopoverDismissalPolicy()
        check(!policy.evaluate(pointer: NSPoint(x: 600, y: 600), mousePressed: true,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    func pressBeganInsideThenDraggedOutsideStaysOpenUntilRelease() {
        var policy = PopoverDismissalPolicy()
        check(!policy.evaluate(pointer: NSPoint(x: 1000, y: 600), mousePressed: true,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(!policy.evaluate(pointer: outside, mousePressed: true,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(!policy.evaluate(pointer: outside, mousePressed: false,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(policy.evaluate(pointer: outside, mousePressed: true,
                              buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    func pointerMovementWithoutPressNeverCloses() {
        var policy = PopoverDismissalPolicy()
        for _ in 0..<5 {
            check(!policy.evaluate(pointer: outside, mousePressed: false,
                                   buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        }
        check(policy.evaluate(pointer: outside, mousePressed: true,
                              buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    func freshPressOutsideClosesWhenFramesAreMissing() {
        var policy = PopoverDismissalPolicy()
        check(policy.evaluate(pointer: outside, mousePressed: true,
                              buttonRect: nil, popoverFrame: nil, hoverPanelFrame: nil))
    }

    func heldPressOutsideFiresOnlyOnce() {
        var policy = PopoverDismissalPolicy()
        check(policy.evaluate(pointer: outside, mousePressed: true,
                              buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(!policy.evaluate(pointer: outside, mousePressed: true,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    func monitorNotedInsidePressDraggedOutBeforeFirstTickStaysOpen() {
        var policy = PopoverDismissalPolicy()
        policy.notePressBeganInside()
        check(!policy.evaluate(pointer: outside, mousePressed: true,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(!policy.evaluate(pointer: outside, mousePressed: true,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(!policy.evaluate(pointer: outside, mousePressed: false,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(policy.evaluate(pointer: outside, mousePressed: true,
                              buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    func monitorJudgesByEventLocationWhenPointerMovedOutsideBeforeHandling() {
        var policy = PopoverDismissalPolicy()
        check(!PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: NSPoint(x: 600, y: 600), buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: outside, buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        policy.notePressBeganInside()
        check(!policy.evaluate(pointer: outside, mousePressed: true,
                               buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }

    func monitorJudgesByEventLocationWhenPointerMovedInsideBeforeHandling() {
        var policy = PopoverDismissalPolicy()
        check(PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: outside, buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(!PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: NSPoint(x: 600, y: 600), buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        check(policy.evaluate(pointer: outside, mousePressed: true,
                              buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
    }
}
