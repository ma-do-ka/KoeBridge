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

    @Test func globalEventScreenLocationIsTheEventLocationInside() {
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 600, y: 600),
                                       modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        #expect(KoeBridgeAppDelegate.screenLocation(of: event) == NSPoint(x: 600, y: 600))
    }

    @Test func globalEventScreenLocationIsTheEventLocationOutside() {
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 100, y: 100),
                                       modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        #expect(KoeBridgeAppDelegate.screenLocation(of: event) == NSPoint(x: 100, y: 100))
    }

    @Test func localEventScreenLocationIsConvertedFromWindowCoordinates() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 20),
                                       modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        #expect(KoeBridgeAppDelegate.screenLocation(of: event) == NSPoint(x: 110, y: 220))
    }
}
#endif
