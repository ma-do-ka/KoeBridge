#if os(macOS)
import Carbon

/// Presets verified against shipped source / official shortcut documentation.
/// Existing persisted keys (including F8/F9) are preserved by their raw values.
enum ShortcutAction: String, CaseIterable, Identifiable {
    case recording, transformSelection, translateSelection, fixLastInput
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recording: return "録音の開始・終了キー"
        case .transformSelection: return "選択テキストを変換"
        case .translateSelection: return "選択テキストを翻訳"
        case .fixLastInput: return "直前の入力を修正"
        }
    }
}

enum RecordingShortcut: String, CaseIterable, Identifiable {
    case controlOptionSpace
    case controlShiftSpace
    case rightCommand
    case rightOption
    case rightControl
    case rightShift
    case fnKey
    case fnSpace
    case f5, f6, f7, f8, f9, f10, f11, f12, f13

    var id: String { rawValue }

    var label: String {
        switch self {
        case .controlOptionSpace: return "Control + Option + Space（既定）"
        case .controlShiftSpace: return "Control + Shift + Space"
        case .rightCommand: return "右 Command (⌘)"
        case .rightOption: return "右 Option (⌥)"
        case .rightControl: return "右 Control (⌃)"
        case .rightShift: return "右 Shift (⇧)"
        case .fnKey: return "Fn / Globe（キーボード依存）"
        case .fnSpace: return "Fn + Space（競合に注意）"
        case .f5: return "F5"
        case .f6: return "F6"
        case .f7: return "F7"
        case .f8: return "F8"
        case .f9: return "F9"
        case .f10: return "F10"
        case .f11: return "F11"
        case .f12: return "F12"
        case .f13: return "F13"
        }
    }

    /// Bare physical modifiers / Fn+Space cannot be registered with Carbon.
    var usesEventTap: Bool {
        switch self {
        case .rightCommand, .rightOption, .rightControl, .rightShift, .fnKey, .fnSpace: return true
        default: return false
        }
    }

    var modifierKeyCode: Int? {
        switch self {
        case .rightCommand: return 54
        case .rightOption: return 61
        case .rightControl: return 62
        case .rightShift: return 60
        case .fnKey: return 63
        default: return nil
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .controlOptionSpace, .controlShiftSpace, .fnSpace: return UInt32(kVK_Space)
        case .rightCommand: return 54
        case .rightOption: return 61
        case .rightControl: return 62
        case .rightShift: return 60
        case .fnKey: return 63
        case .f5: return UInt32(kVK_F5)
        case .f6: return UInt32(kVK_F6)
        case .f7: return UInt32(kVK_F7)
        case .f8: return UInt32(kVK_F8)
        case .f9: return UInt32(kVK_F9)
        case .f10: return UInt32(kVK_F10)
        case .f11: return UInt32(kVK_F11)
        case .f12: return UInt32(kVK_F12)
        case .f13: return UInt32(kVK_F13)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .controlOptionSpace: return UInt32(controlKey | optionKey)
        case .controlShiftSpace: return UInt32(controlKey | shiftKey)
        default: return 0
        }
    }
}

/// Fixed, typed bindings only. nil means unassigned, not a key shared by
/// every disabled action. No event tap, OS registration or preferences read.
enum InternalShortcutConflict {
    static func owners(
        of proposed: RecordingShortcut?,
        excluding target: ShortcutAction,
        in bindings: [(ShortcutAction, RecordingShortcut?)]
    ) -> [ShortcutAction] {
        guard let proposed else { return [] }
        return bindings.compactMap { action, current in
            guard action != target, current == proposed else { return nil }
            return action
        }
    }
}
#endif
