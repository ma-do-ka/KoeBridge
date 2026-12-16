import Foundation
import XCTest
import KoeBridgeCore

final class SnippetDryRunTests: XCTestCase {
    func testExplicitFixtureNoRecursiveVariable() {
        let rules = [SnippetRule(trigger: "X", template: "a"),
                     SnippetRule(trigger: "XY", template: "{{CLIPBOARD}}")]
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(SnippetDryRun.preview("XY", with: rules, sample: "{{DATE}}", at: date), .shown("{{DATE}}"))
        XCTAssertEqual(SnippetDryRun.preview("XY", with: rules, sample: "", at: date), .shown(""))
        XCTAssertEqual(SnippetDryRun.preview("　", with: rules, sample: "a", at: date), .missing)
        XCTAssertEqual(SnippetDryRun.preview("X", with: [], sample: "a", at: date), .missing)
        XCTAssertEqual(SnippetDryRun.preview("XY", with: rules, sample: String(repeating: "x", count: 4097), at: date), .tooLong)
    }
    func testBudgetAndClockUseExistingRenderer() {
        let date = Date(timeIntervalSince1970: 0)
        let rules = [SnippetRule(trigger: "z", template: "{{DATE}} {{TIME}}")]
        let expected = SnippetExpander.expand("z", rules: rules, context: .init(date: date, clipboardText: nil))
        XCTAssertEqual(SnippetDryRun.preview("z", with: rules, sample: "", at: date), .shown(expected))
        let large = [SnippetRule(trigger: "z", template: String(repeating: "x", count: 4096))]
        XCTAssertEqual(SnippetDryRun.preview(String(repeating: "z", count: 65), with: large, sample: "", at: date), .tooLong)
    }
}
