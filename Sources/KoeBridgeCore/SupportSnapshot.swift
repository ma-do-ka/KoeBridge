/// No free-form fields: only a fixed configured-engine tag and six booleans can leave this formatter.
public struct SupportSnapshot: Equatable, Sendable {
    public enum Engine: String, Sendable { case apple, gemini, amivoice }
    public let text: String

    public init(engine: Engine, automatic: Bool, pending: Bool, recording: Bool,
                meeting: Bool, replay: Bool, historyIssue: Bool) {
        func flag(_ value: Bool) -> String { value ? "yes" : "no" }
        text = [
            "KoeBridge support v1", "configured_engine=\(engine.rawValue)",
            "auto_insert=\(flag(automatic))", "pending=\(flag(pending))",
            "recording=\(flag(recording))", "meeting=\(flag(meeting))",
            "replay=\(flag(replay))", "history_issue=\(flag(historyIssue))"
        ].joined(separator: "\n")
    }
}
