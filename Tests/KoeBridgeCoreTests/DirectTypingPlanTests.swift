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
    @Test func oversizedCombiningSequenceSplitsBetweenScalars() {
        let cluster = "e" + String(repeating: "\u{0301}\u{0327}", count: 20)
        let text = "A" + cluster + "B"
        #expect(cluster.count == 1)

        let pieces = UnicodeTypingPlan.chunks(text, maximumUTF16Units: 16)
        #expect(pieces.map { $0.utf16.count } == [1, 16, 16, 9, 1])
        #expect(Array(pieces.joined().utf16) == Array(text.utf16))
    }
    @Test func oversizedZWJSequenceSplitsBetweenScalars() {
        let cluster = "👩" + String(repeating: "\u{200D}👧\u{200D}👩", count: 5)
        let text = "A" + cluster + "B"
        #expect(cluster.count == 1)

        let pieces = UnicodeTypingPlan.chunks(text, maximumUTF16Units: 16)
        // After 15 units, the next emoji needs both units of its surrogate pair.
        #expect(pieces.map { $0.utf16.count } == [1, 15, 15, 2, 1])
        #expect(Array(pieces.joined().utf16) == Array(text.utf16))
    }
    @Test func newlinesCannotSendChat() {
        #expect(UnicodeTypingPlan.safeText("A\r\nB\tC") == "A B C")
    }
    @Test func oneUnitLimitPreservesSupplementaryScalar() {
        #expect(UnicodeTypingPlan.chunks("a😀b", maximumUTF16Units: 1) == ["a", "😀", "b"])
    }
    @Test func longText() {
        let text = String(repeating: "日本語Qwen3🙂", count: 100)
        let pieces = UnicodeTypingPlan.chunks(text)
        #expect(pieces.joined() == text)
        #expect(pieces.allSatisfy { $0.utf16.count <= 16 })
    }
}
