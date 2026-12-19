import Foundation
import Testing
import KoeBridgeCore

struct PopoverDismissalPolicyTests {
    private let button = NSRect(x: 1000, y: 880, width: 40, height: 24)
    private let popover = NSRect(x: 900, y: 500, width: 320, height: 380)
    private let hover = NSRect(x: 534, y: 500, width: 360, height: 360)
    private let outside = NSPoint(x: 100, y: 100)

    @Test func staticChecksOnly() {
        #expect(PopoverDismissalPolicy.shouldCloseOnMouseDown(
            at: outside, buttonRect: button, popoverFrame: popover, hoverPanelFrame: hover))
        #expect(!PopoverDismissalPolicy.isInside(outside, buttonRect: button,
                                                 popoverFrame: popover, hoverPanelFrame: hover))
        #expect(PopoverDismissalPolicy.isInside(NSPoint(x: 1000, y: 600), buttonRect: button,
                                                popoverFrame: popover, hoverPanelFrame: hover))
    }
}
