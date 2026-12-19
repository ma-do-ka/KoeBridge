import Foundation

/// Pure dismissal decision for the status popover, whose NSPopover behavior
/// is .applicationDefined: the app owns closing. Two feeds share this policy:
/// the NSEvent monitors (each mouse-down is a fresh press) and a watchdog
/// timer that polls the global mouse-button state, because menu-bar scene
/// interactions can consume a click before any monitor sees it.
///
/// Rules:
/// - Pointer movement alone never closes.
/// - A press closes only when it starts outside every keep-open region
///   (status button, popover frame, visible history hover panel frame).
/// - A press that started inside a region never closes mid-press, so
///   dragging out of the popover or pressing the hover panel's buttons
///   behaves exactly as before.
/// - A missing frame (nil) counts as "not inside": a region that cannot be
///   located must not veto closing.
public struct PopoverDismissalPolicy {
    public private(set) var pressInProgress = false
    private var pressBeganInside = false

    public init() {}

    public static func isInside(_ point: NSPoint, buttonRect: NSRect?,
                                popoverFrame: NSRect?, hoverPanelFrame: NSRect?) -> Bool {
        if let buttonRect, buttonRect.contains(point) { return true }
        if let popoverFrame, popoverFrame.contains(point) { return true }
        if let hoverPanelFrame, hoverPanelFrame.contains(point) { return true }
        return false
    }

    /// Stateless check for the event monitors: a mouse-down outside every
    /// keep-open region closes.
    public static func shouldCloseOnMouseDown(at point: NSPoint, buttonRect: NSRect?,
                                              popoverFrame: NSRect?, hoverPanelFrame: NSRect?) -> Bool {
        !isInside(point, buttonRect: buttonRect, popoverFrame: popoverFrame, hoverPanelFrame: hoverPanelFrame)
    }

    /// Stateful check for the watchdog timer. Call on every tick with the
    /// current global mouse-button state; returns true exactly once per
    /// press, on the first tick that observes a press which began outside
    /// every keep-open region.
    public mutating func evaluate(pointer: NSPoint, mousePressed: Bool, buttonRect: NSRect?,
                                  popoverFrame: NSRect?, hoverPanelFrame: NSRect?) -> Bool {
        guard mousePressed else {
            pressInProgress = false
            pressBeganInside = false
            return false
        }
        if pressInProgress { return false }
        pressInProgress = true
        pressBeganInside = Self.isInside(pointer, buttonRect: buttonRect,
                                         popoverFrame: popoverFrame, hoverPanelFrame: hoverPanelFrame)
        return !pressBeganInside
    }

    /// Records a press that an event monitor observed beginning inside a
    /// keep-open region. The watchdog polls button state and cannot see
    /// where a press began: if a press starts inside (e.g. on the hover
    /// panel) and is dragged outside before the watchdog's first tick,
    /// the first observed position is already outside and the press would
    /// be misjudged as an outside press. A monitor that did see the press
    /// begin inside notes it here, and the watchdog then treats the press
    /// as inside-started for its whole duration.
    ///
    /// Guarantee limit: the note covers only presses a monitor actually
    /// observed. If the press event itself is lost (no monitor saw it)
    /// and the pointer has already left the region by the watchdog's
    /// first observing tick, the watchdog still judges by that first
    /// observed position; likewise a release and a new press that both
    /// fall inside one polling interval are indistinguishable from one
    /// continuous press to the watchdog.
    public mutating func notePressBeganInside() {
        pressInProgress = true
        pressBeganInside = true
    }

    public mutating func reset() {
        pressInProgress = false
        pressBeganInside = false
    }
}
