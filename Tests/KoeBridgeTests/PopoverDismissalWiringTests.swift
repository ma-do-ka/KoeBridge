#if os(macOS)
import AppKit
import Testing
@testable import KoeBridge

@MainActor struct PopoverDismissalWiringTests {
    @Test func hoverPanelReportsNoFrameAndNoContainmentBeforeFirstShow() {
        let controller = HistoryHoverPanelController()
        #expect(controller.visibleFrame == nil)
        #expect(!controller.contains(NSPoint(x: 0, y: 0)))
        #expect(!controller.contains(NSPoint(x: 10_000, y: 10_000)))
    }

    @Test func hoverPanelStillReportsNoFrameAfterHideWithoutShow() {
        let controller = HistoryHoverPanelController()
        controller.hide()
        #expect(controller.visibleFrame == nil)
        #expect(!controller.contains(NSPoint(x: 0, y: 0)))
    }

    @Test func visibleFrameAndContainsAgreeWhileHidden() {
        let controller = HistoryHoverPanelController()
        let points = [NSPoint(x: -100, y: -100), NSPoint(x: 0, y: 0),
                      NSPoint(x: 500, y: 500), NSPoint(x: 2000, y: 1200)]
        for point in points {
            #expect(controller.contains(point) == (controller.visibleFrame?.contains(point) ?? false))
        }
    }
}
#endif
