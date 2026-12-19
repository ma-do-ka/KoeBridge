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
}
