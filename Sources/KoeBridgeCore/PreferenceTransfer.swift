/// Explicit, closed schema. The serialized form cannot contain arbitrary user data.
public struct PreferenceTransfer: Equatable, Sendable {
    public let preview: Bool
    public let spacing: Bool
    public let punctuation: Bool

    public let appleRecognitionMode: AppleRecognitionMode?
    public static let maximumCodeLength = 15

    public init(preview: Bool, spacing: Bool, punctuation: Bool,
                appleRecognitionMode: AppleRecognitionMode? = nil) {
        self.preview = preview
        self.spacing = spacing
        self.punctuation = punctuation
        self.appleRecognitionMode = appleRecognitionMode
    }

    public var code: String {
        let flags = [preview, spacing, punctuation].map { $0 ? "1" : "0" }.joined()
        guard let appleRecognitionMode else { return "KB-PREFS/1:" + flags }
        return "KB-PREFS/2:" + flags + (appleRecognitionMode == .accuracy ? "1" : "0")
    }

    public init?(code: String) {
        let hasMode: Bool
        switch code.utf8.count {
        case 14 where code.hasPrefix("KB-PREFS/1:"): hasMode = false
        case Self.maximumCodeLength where code.hasPrefix("KB-PREFS/2:"): hasMode = true
        default: return nil
        }
        let bits = Array(code.utf8.dropFirst(11))
        guard bits.allSatisfy({ $0 == 48 || $0 == 49 }) else { return nil }
        let mode: AppleRecognitionMode? = hasMode ? (bits[3] == 49 ? .accuracy : .speed) : nil
        self.init(preview: bits[0] == 49, spacing: bits[1] == 49, punctuation: bits[2] == 49,
                  appleRecognitionMode: mode)
        guard self.code.utf8.elementsEqual(code.utf8) else { return nil }
    }

    public var summary: String {
        let flags = "途中表示 \(preview ? "オン" : "オフ") ｜ 日本語の空白整理 \(spacing ? "オン" : "オフ") ｜ 句読点整理 \(punctuation ? "オン" : "オフ")"
        guard let appleRecognitionMode else { return flags }
        return flags + " ｜ Appleの認識 " + appleRecognitionMode.label
    }
}
