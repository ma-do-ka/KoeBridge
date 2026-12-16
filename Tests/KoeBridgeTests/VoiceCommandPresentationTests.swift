#if os(macOS)
import Foundation
import AppKit
import KoeBridgeCore
import Testing
@testable import KoeBridge

@MainActor struct SettingsSearchPresentationTests {
    private let first = SettingsSearchEntry(id: "one", section: .voice, title: "入力", keywords: "")
    private let second = SettingsSearchEntry(id: "two", section: .history, title: "履歴", keywords: "")

    @Test func firstResultCountEdgesAndEmptyAreAnnounced() {
        var cursor = SettingsSearchCursor()
        let rows = [first, second]
        let initial = cursor.move(0, in: rows)
        #expect(initial.contains("2件中1件目、入力"))
        let atStart = cursor.move(-1, in: rows)
        #expect(atStart.hasPrefix("先頭です"))
        let next = cursor.move(1, in: rows)
        #expect(next.contains("2件中2件目、履歴"))
        let atEnd = cursor.move(1, in: rows)
        #expect(atEnd.hasPrefix("最後です"))
        #expect(cursor.target(rows)?.id == second.id)
        #expect(cursor.target([first])?.id == first.id)
        let empty = cursor.move(0, in: [])
        #expect(empty.contains("0件"))
        #expect(cursor.target([]) == nil)
        #expect(cursor.chosen == nil)
    }

    @Test func fieldEditorCompositionProtectsSearchActions() {
        let editor = NSTextView(frame: .zero)
        editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(SettingsSearchCursor.composing(editor))
        editor.unmarkText()
        #expect(!SettingsSearchCursor.composing(editor))
        #expect(!SettingsSearchCursor.composing(nil))
    }

    @Test func returningToSearchInvalidatesAnEarlierFocusRequest() {
        var paths = SettingsNavigation()
        paths.focus(second)
        let prior = paths.focusRequest
        #expect(prior?.id == second.id)
        paths.select(paths.selected)
        #expect(paths.focusRequest == nil)
        paths.focus(second)
        #expect(paths.focusRequest != prior)
        #expect(SettingsSearchCursor.minimumWindow == NSSize(width: 850, height: 610))
    }
}

@MainActor struct VoiceCommandPresentationTests {
    @Test func shortcutTablesPreservePersistedValuesAndKeyBindings() throws {
        let actions = ["recording", "transformSelection", "translateSelection", "fixLastInput"]
        #expect(ShortcutAction.allCases.map(\.rawValue) == actions)
        for (action, rawValue) in zip(ShortcutAction.allCases, actions) {
            #expect(ShortcutAction(rawValue: rawValue) == action)
        }

        let bindings: [(raw: String, key: Int, modifierKey: Int?, mask: Int, eventTap: Bool)] = [
            ("controlOptionSpace", 49, nil, 0x1800, false),
            ("controlShiftSpace", 49, nil, 0x1200, false),
            ("rightCommand", 54, 54, 0, true),
            ("rightOption", 61, 61, 0, true),
            ("rightControl", 62, 62, 0, true),
            ("rightShift", 60, 60, 0, true),
            ("fnKey", 63, 63, 0, true),
            ("fnSpace", 49, nil, 0, true),
            ("f5", 96, nil, 0, false),
            ("f6", 97, nil, 0, false),
            ("f7", 98, nil, 0, false),
            ("f8", 100, nil, 0, false),
            ("f9", 101, nil, 0, false),
            ("f10", 109, nil, 0, false),
            ("f11", 103, nil, 0, false),
            ("f12", 111, nil, 0, false),
            ("f13", 105, nil, 0, false),
        ]
        #expect(RecordingShortcut.allCases.map(\.rawValue) == bindings.map { $0.raw })
        for binding in bindings {
            let shortcut = try #require(RecordingShortcut(rawValue: binding.raw))
            #expect(shortcut.rawValue == binding.raw)
            #expect(shortcut.keyCode == UInt32(binding.key))
            #expect(shortcut.modifierKeyCode == binding.modifierKey)
            #expect(shortcut.modifiers == UInt32(binding.mask))
            #expect(shortcut.usesEventTap == binding.eventTap)
        }
    }

    @Test func commandGateReasonsUseJapaneseDetail() {
        for token in ["suppressed", "acoustic_review_required", "review_required", "review_incomplete",
                      "review_command_mismatch", "automatic_input_disabled"] {
            let suffix = VoiceController.commandReasonSuffix(token)
            #expect(suffix.hasPrefix("（") && suffix.hasSuffix("）"))
            #expect(!suffix.contains(token))
            #expect(suffix.range(of: "[A-Za-z_]", options: .regularExpression) == nil)
        }
    }

    @Test func commandDeliveryReasonsUseJapaneseDetail() {
        for token in ["delivery_cancelled_before_post", "delivery_cancelled_after_partial_post",
                      "delivery_cancelled_after_post", "accessibility_not_granted", "post_event_permission_missing",
                      "empty_typing_payload", "target_not_captured", "target_unavailable_at_delivery",
                      "secure_text_field", "current_target_not_text_input", "command_baseline_unavailable",
                      "field_value_unavailable_on_recheck", "field_value_or_selection_changed",
                      "event_source_unavailable", "keyboard_event_unavailable", "posted_without_observable_edit",
                      "posted_receipt_timeout", "active_app_changed", "focused_field_changed", "focused_window_changed",
                      "caret_or_selection_changed", "prior_input_unverified", "frontmost_application_unavailable",
                      "focused_element_unavailable_on_recheck", "focused_window_invalid_on_recheck",
                      "focused_window_unavailable_on_recheck", "focused_element_owner_changed",
                      "focused_element_owner_unavailable", "captured_selection_invalid",
                      "selection_value_invalid_on_recheck", "selection_unavailable_on_recheck",
                      "focus_verification_failed", "posted_then_active_app_changed", "posted_then_focused_field_changed"] {
            let suffix = VoiceController.commandReasonSuffix(token)
            #expect(!suffix.isEmpty)
            #expect(!suffix.contains(token))
            #expect(suffix.range(of: "[A-Za-z_]", options: .regularExpression) == nil)
        }
        #expect(VoiceController.commandReasonSuffix("delivery_cancelled_after_post") == "（入力後の確認を取り消しました）")
    }

    @Test func unknownReasonsOmitTheEntireParenthetical() {
        #expect(VoiceController.commandReasonSuffix("future_internal_reason") == "")
        #expect(VoiceController.commandReasonSuffix("posted_then_future_internal_reason") == "")
        #expect(VoiceController.commandReasonSuffix("") == "")
    }
}
#endif
