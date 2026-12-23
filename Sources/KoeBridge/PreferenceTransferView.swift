#if os(macOS)
import SwiftUI
import KoeBridgeCore

struct PreferenceTransferView: View {
    @ObservedObject var controller: VoiceController
    @State private var draft = ""
    @State private var notice = ""
    @State private var previous: PreferenceTransfer?

    private var current: PreferenceTransfer {
        .init(preview: controller.progressivePreviewEnabled, spacing: controller.normalizeJapaneseSpacing,
              punctuation: controller.textContextCheckEnabled, appleRecognitionMode: controller.appleRecognitionMode)
    }

    private func replace(with value: PreferenceTransfer) {
        guard !controller.hasPendingWork, !controller.benchRecordingActive else {
            notice = "処理の完了後にもう一度試してください。"; return
        }
        previous = current
        controller.progressivePreviewEnabled = value.preview
        controller.normalizeJapaneseSpacing = value.spacing
        controller.textContextCheckEnabled = value.punctuation
        if let mode = value.appleRecognitionMode { controller.appleRecognitionMode = mode }
        draft = ""
        notice = "表示中の設定を復元しました。"
    }

    var body: some View {
        DisclosureGroup("設定をバックアップ・復元") {
            VStack(alignment: .leading, spacing: 8) {
                Text("APIキー・音声・履歴・登録語・アプリ設定・権限は含みません。現在のコードを控えてください。")
                Text(current.summary)
                Text(verbatim: current.code).textSelection(.enabled)
                Button("現在のコードをコピー") {
                    notice = TextInsertion.copy(current.code) ? "コピーしました。" : "コピーできません。コードを選択してください。"
                }
                TextField("復元コード", text: $draft).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("復元する設定コード")
                    .onChange(of: draft) { _, newValue in
                        if newValue.utf8.count > PreferenceTransfer.maximumCodeLength { draft = "!" }
                    }
                if let value = PreferenceTransfer(code: draft) {
                    Text("復元後：\(value.summary)")
                    Button("この設定を復元") { replace(with: value) }.disabled(value == current)
                } else if !draft.isEmpty {
                    Text("対応していないコードです。控えたコードをそのまま入力してください。")
                }
                if let previous {
                    Button("直前に戻す") { replace(with: previous) }
                }
                if !notice.isEmpty { Text(notice).accessibilityLabel("操作結果：\(notice)") }
            }.padding(.top, 8)
        }
    }
}
#endif
