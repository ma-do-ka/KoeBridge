import Foundation

/// Offline consent rehearsal only. Every request and reply is a bundled fixture.
public enum TermCandidateTrial: String, CaseIterable, Identifiable, Sendable {
    case python, sec, studio
    public var id: String { rawValue }
    public var reference: String {
        switch self {
        case .python: return "https://docs.python.org/3/"
        case .sec: return "https://www.sec.gov/edgar"
        case .studio: return "https://aistudio.google.com/"
        }
    }
    public var request: String { "資料：\(reference)\nこの公開資料の専門用語だけを抽出してください。" }
    public var notice: String {
        "通常の音声入力とは別の利用枠です。実送信時の費用に上限は保証できません。この試行では送信も登録もしません。"
    }
    public func candidates(confirmed: Bool, for source: String) -> [String] {
        guard confirmed, source == reference else { return [] }
        switch self {
        case .python: return ["Python", "asyncio"]
        case .sec: return ["EDGAR", "Form 10-K"]
        case .studio: return ["Google AI Studio", "Gemini"]
        }
    }
}
