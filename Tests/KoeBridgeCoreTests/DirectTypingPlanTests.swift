import Testing
@testable import KoeBridgeCore

struct DirectTypingPlanTests {
    @Test func japaneseAndEnglish() {
        let text = "日本語をGitHubで使う😀"
        #expect(UnicodeTypingPlan.chunks(text).joined() == text)
    }
    @Test func graphemeClusters() {
        let text = "👩🏽‍💻👨‍👩‍👧‍👦🙂"
        #expect(UnicodeTypingPlan.chunks(text, maximumUTF16Units: 8).joined() == text)
    }
    @Test func newlinesCannotSendChat() {
        #expect(UnicodeTypingPlan.safeText("A\r\nB\tC") == "A B C")
    }
    @Test func oneUnitLimitPreservesSupplementaryScalar() {
        #expect(UnicodeTypingPlan.chunks("a😀b", maximumUTF16Units: 1) == ["a", "😀", "b"])
    }

    @Test func combiningGraphemesFitOrSplitOnlyAtScalarBoundaries() {
        let fifteen = "a" + String(repeating: "\u{0301}", count: 14)
        let sixteen = "a" + String(repeating: "\u{0301}", count: 15)
        let seventeen = "a" + String(repeating: "\u{0301}", count: 16)

        #expect(fifteen.utf16.count == 15)
        #expect(sixteen.utf16.count == 16)
        #expect(seventeen.utf16.count == 17)
        #expect(UnicodeTypingPlan.chunks(fifteen, maximumUTF16Units: 16) == [fifteen])
        #expect(UnicodeTypingPlan.chunks(sixteen, maximumUTF16Units: 16) == [sixteen])

        let pieces = UnicodeTypingPlan.chunks(seventeen, maximumUTF16Units: 16)
        #expect(pieces.count > 1)
        #expect(!pieces.contains(where: \.isEmpty))
        #expect(Array(pieces.joined().utf16) == Array(UnicodeTypingPlan.safeText(seventeen).utf16))
    }

    @Test func zwjAndVariationSelectorChunksKeepSupplementaryScalarsWhole() {
        let zwj = "👩‍💻"
        let variationSelector = "✈️"

        let zwjPieces = UnicodeTypingPlan.chunks(zwj, maximumUTF16Units: 3)
        #expect(zwjPieces == ["👩‍", "💻"])
        #expect(!zwjPieces.contains(where: \.isEmpty))
        #expect(Array(zwjPieces.joined().utf16) == Array(UnicodeTypingPlan.safeText(zwj).utf16))

        let variationPieces = UnicodeTypingPlan.chunks(variationSelector, maximumUTF16Units: 1)
        #expect(variationPieces == ["✈", "\u{FE0F}"])
        #expect(!variationPieces.contains(where: \.isEmpty))
        #expect(Array(variationPieces.joined().utf16) == Array(UnicodeTypingPlan.safeText(variationSelector).utf16))
    }

    @Test func chunksUseSanitizedTextForNewlinesTabsAndControls() {
        let input = "A\n\tB\u{0001}\r\nC\u{0085}D\u{2028}E\u{2029}F\u{007F}G"
        let pieces = UnicodeTypingPlan.chunks(input, maximumUTF16Units: 3)

        #expect(!pieces.contains(where: \.isEmpty))
        #expect(Array(pieces.joined().utf16) == Array(UnicodeTypingPlan.safeText(input).utf16))
        // DEL is dropped outright, unlike the whitespace controls above.
        #expect(pieces.joined() == "A B C D E FG")
    }

    @Test func supplementaryScalarIsAnExceptionAtOneUnitLimit() {
        for limit in 1...3 {
            #expect(UnicodeTypingPlan.chunks("😀", maximumUTF16Units: limit) == ["😀"])
        }
    }

    @Test func longText() {
        let text = String(repeating: "日本語Qwen3🙂", count: 100)
        let pieces = UnicodeTypingPlan.chunks(text)
        #expect(pieces.joined() == text)
        #expect(pieces.allSatisfy { $0.utf16.count <= 16 })
    }
}
