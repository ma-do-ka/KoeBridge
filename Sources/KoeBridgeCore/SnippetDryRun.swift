import Foundation

/// Exercise the real rule order and expansion budget without touching a pasteboard.
public enum SnippetDryRun {
    public enum Result: Equatable, Sendable {
        case missing, tooLong, shown(String)
    }
    public static func preview(_ text: String, with rules: [SnippetRule], sample: String, at date: Date) -> Result {
        guard text.utf8.count <= 4096, sample.utf8.count <= 4096 else { return .tooLong }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              rules.contains(where: { !$0.trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return .missing }
        let result = SnippetExpander.expansion(text, rules: rules, date: date) { sample }
        return result.budgetExhausted ? .tooLong : .shown(result.text)
    }
}
