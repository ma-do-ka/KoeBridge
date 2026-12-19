import Foundation

/// UI feedback is deliberately separate from the session state machine.
/// Submission without a verified receipt has its own visible state.
public enum OverlayFeedback: String, Equatable, Sendable {
    case commandCancelled, commandNewline, commandParagraph, commandBlocked, commandFailed
    case transforming, transformCopied, transformFailed
    case hidden
    case preparing
    case recording
    case ending
    case processing
    case checking
    case noInput
    case sent
    case sentUnconfirmed
    case saved, notSaved, deferredUnsent, deferredPartial, deferredUnconfirmed
    case heldForReview
    case failed

    public var message: String {
        switch self {
        case .commandCancelled: return "入力をキャンセルしました"
        case .commandNewline: return "改行しました"
        case .commandParagraph: return "段落を変えました"
        case .commandBlocked: return "コマンドとして実行できませんでした（安全確認）"
        case .commandFailed: return "コマンドの入力を確認できませんでした"
        case .transforming: return "選択テキストを変換中…"
        case .transformCopied: return "変換結果をコピーしました。入力先を確認してください"
        case .transformFailed: return "選択テキストの変換を完了できませんでした"
        case .hidden: return ""
        case .preparing: return "マイクを準備しています…"
        case .recording: return "話してください…"
        case .ending: return "録音を終了しています…"
        case .processing: return "文字起こしを確定しています…"
        case .checking: return "追加チェック中…"
        case .noInput: return "音声入力なし"
        case .sentUnconfirmed: return "入力は受理未確認です。入力先を確認してください"
        case .sent: return "入力イベントを送信しました"
        case .deferredUnsent: return "前の入力は未送信です。履歴を確認してください"
        case .deferredPartial: return "前の入力は部分送信です。履歴と入力先を確認してください"
        case .deferredUnconfirmed: return "前の入力は受理未確認です。再送前に入力先を確認してください"
        case .notSaved: return "文字起こしは未保存です"
        case .saved: return "文字起こしを履歴に保存しました"
        case .heldForReview: return "発話を確認できず保留しました。文章をコピーしました"
        case .failed: return "文字起こしを確認できませんでした"
        }
    }

    /// A previous take must never hide or overwrite the overlay for a new one.
    public static func mayUpdate(owner: UUID?, resolved: UUID, newRecordingActive: Bool) -> Bool {
        owner == resolved && !newRecordingActive
    }
}
