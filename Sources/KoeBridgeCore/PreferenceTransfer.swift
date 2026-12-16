/// Explicit, closed schema. The serialized form cannot contain arbitrary user data.
public struct PreferenceTransfer: Equatable, Sendable {
    public let preview: Bool
    public let spacing: Bool
    public let punctuation: Bool

    public init(preview: Bool, spacing: Bool, punctuation: Bool) {
        self.preview = preview
        self.spacing = spacing
        self.punctuation = punctuation
    }

    public var code: String {
        "KB-PREFS/1:" + [preview, spacing, punctuation].map { $0 ? "1" : "0" }.joined()
    }

    public init?(code: String) {
        guard code.utf8.count == 14, code.hasPrefix("KB-PREFS/1:") else { return nil }
        let bits = Array(code.utf8.suffix(3))
        guard bits.allSatisfy({ $0 == 48 || $0 == 49 }) else { return nil }
        self.init(preview: bits[0] == 49, spacing: bits[1] == 49, punctuation: bits[2] == 49)
        guard self.code.utf8.elementsEqual(code.utf8) else { return nil }
    }

    public var summary: String {
        "途中表示 \(preview ? "オン" : "オフ") ｜ 日本語の空白整理 \(spacing ? "オン" : "オフ") ｜ 句読点整理 \(punctuation ? "オン" : "オフ")"
    }
}
