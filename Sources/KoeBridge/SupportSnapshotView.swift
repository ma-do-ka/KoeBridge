#if os(macOS)
import SwiftUI
import KoeBridgeCore

struct SupportSnapshotView: View {
    @ObservedObject var controller: VoiceController
    @State private var snapshot: SupportSnapshot?
    @State private var notice = ""

    private var engine: SupportSnapshot.Engine {
        switch controller.requestedMode {
        case .local: return .apple
        case .gemini: return .gemini
        case .amivoice: return .amivoice
        }
    }

    var body: some View {
        DisclosureGroup("問い合わせ用の診断メモ") {
            VStack(alignment: .leading, spacing: 8) {
                Text("グローバル設定の認識方法と動作状態だけをまとめます。実効エンジンは異なる場合があります。音声・本文・アプリ名・ログ・キーは含みません。送信はしません。")
                Button(snapshot == nil ? "診断メモを作る" : "現在の状態で作り直す") {
                    snapshot = SupportSnapshot(engine: engine, automatic: controller.automaticPaste,
                        pending: controller.hasPendingWork, recording: controller.isRecording,
                        meeting: controller.meetingRunning, replay: controller.replayRecordID != nil,
                        historyIssue: !controller.historyProblem.isEmpty)
                    notice = ""
                }
                if let snapshot {
                    Text(verbatim: snapshot.text).textSelection(.enabled)
                    Button("表示中の内容をコピー") {
                        notice = TextInsertion.copy(snapshot.text) ? "コピーしました。送信前に内容を確認してください。" : "コピーできません。表示中の内容を選択してください。"
                    }.accessibilityHint("表示中の診断メモだけをクリップボードに保存します")
                    Button("表示を消す") { self.snapshot = nil; notice = "" }
                }
                if !notice.isEmpty { Text(notice).accessibilityLabel("操作結果：\(notice)") }
            }.padding(.top, 8)
        }
    }
}
#endif
