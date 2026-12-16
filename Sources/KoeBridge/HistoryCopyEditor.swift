#if os(macOS)
import SwiftUI
import KoeBridgeCore

struct HistoryCopyEditor: View {
    @ObservedObject var controller: VoiceController
    let original: TranscriptRecord
    @State private var draft: String
    @State private var notice = ""
    @Environment(\.dismiss) private var dismiss

    init(controller: VoiceController, original: TranscriptRecord) {
        self.controller = controller
        self.original = original
        _draft = State(initialValue: original.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("コピー用に編集").font(.title2).bold()
            Text("下書きは閉じると消えます。元の履歴は変わりません。挿入や学習は行いません。")
            Text(original.delivery.label).font(.callout)
            TextEditor(text: $draft)
                .font(.body).accessibilityLabel("コピー用の下書き")
                .onChange(of: draft) { notice = "" }
            let available = HistoryCopyPolicy.canCopy(original, in: controller.history, draft: draft)
            if !available {
                Text("元の項目が変わったか、文章が空または上限を超えています。元の履歴を確認してください。")
            }
            if !notice.isEmpty { Text(notice).accessibilityLabel("操作結果：\(notice)") }
            HStack {
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("編集結果をコピー") {
                    guard HistoryCopyPolicy.canCopy(original, in: controller.history, draft: draft) else {
                        notice = "履歴が変わりました。選び直してください。"; return
                    }
                    notice = TextInsertion.copy(draft) ? "コピーしました。" : "コピーに失敗しました。もう一度お試しください。"
                }.disabled(!available).keyboardShortcut("c", modifiers: [.command, .shift])
            }
        }.padding(18).frame(width: 520, height: 365)
    }
}
#endif
