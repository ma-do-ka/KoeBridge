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

}
#endif
