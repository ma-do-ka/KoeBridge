#if os(macOS)
import Testing
@testable import KoeBridge

struct ShortcutConflictTests {
    @Test func exactAssignmentMatrix() {
        for target in ShortcutAction.allCases {
            for owner in ShortcutAction.allCases {
                for old in RecordingShortcut.allCases {
                    for proposed in RecordingShortcut.allCases {
                        let result = InternalShortcutConflict.owners(
                            of: proposed, excluding: target, in: [(owner, old)]
                        )
                        let expected: [ShortcutAction] = owner != target && old == proposed ? [owner] : []
                        #expect(result == expected)
                    }
                }
            }
        }
    }

    @Test func unsetSelfAndMultipleOwnersAreDifferent() {
        let bindings: [(ShortcutAction, RecordingShortcut?)] = [
            (.recording, .f8), (.transformSelection, nil),
            (.translateSelection, .f8), (.fixLastInput, .f8)
        ]
        func owners(_ choice: RecordingShortcut?) -> [ShortcutAction] {
            InternalShortcutConflict.owners(of: choice, excluding: .recording, in: bindings)
        }
        #expect(owners(nil).isEmpty)
        #expect(owners(.f7).isEmpty)
        #expect(owners(.f8) == [.translateSelection, .fixLastInput])
        #expect(owners(.f9).isEmpty)
        #expect(owners(RecordingShortcut(rawValue: "F8")).isEmpty)
        #expect(owners(RecordingShortcut(rawValue: "f8")) == [.translateSelection, .fixLastInput])
        #expect(owners(.f8) == [.translateSelection, .fixLastInput])
    }

    @Test func sharedKeycodeOrModifierIsNotEnough() {
        let bindings: [(ShortcutAction, RecordingShortcut?)] = [
            (.recording, .controlOptionSpace), (.transformSelection, .fnKey),
            (.translateSelection, .rightShift), (.fixLastInput, nil)
        ]
        for choice in [RecordingShortcut.controlShiftSpace, .fnSpace, .rightOption] {
            let owners = InternalShortcutConflict.owners(of: choice, excluding: .fixLastInput, in: bindings)
            #expect(owners.isEmpty)
        }
        #expect(InternalShortcutConflict.owners(of: .fnKey, excluding: .transformSelection, in: bindings).isEmpty)
    }
}
#endif
