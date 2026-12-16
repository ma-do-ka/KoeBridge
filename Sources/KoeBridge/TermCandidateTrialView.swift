#if os(macOS)
import SwiftUI
import KoeBridgeCore

struct TermCandidateTrialView: View {
    @State private var source = TermCandidateTrial.python
    @State private var approved: TermCandidateTrial?

    var body: some View {
        DisclosureGroup("Antigravity 語彙候補の体験（見本・通信なし）") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("公開資料", selection: $source) {
                    ForEach(TermCandidateTrial.allCases) { row in
                        Text(verbatim: row.reference).tag(row)
                    }
                }.onChange(of: source) { approved = nil }
                Text("送信前に確認する全文（見本）").bold()
                Text(verbatim: source.request).textSelection(.enabled)
                Text(source.notice).fixedSize(horizontal: false, vertical: true)
                Button("内容と費用条件を確認して見本を表示") { approved = source }
                    .accessibilityHint("録音や履歴、辞書は読みません。外部には送りません。")
                if approved == source {
                    Text("固定の例です。使う語だけを選択し、上の用語欄に手動で追加してください。")
                    ForEach(source.candidates(confirmed: true, for: source.reference), id: \.self) { word in
                        Text(verbatim: word).textSelection(.enabled)
                    }
                    Button("見本を閉じる") { approved = nil }
                }
            }.padding(.top, 8)
        }
    }
}
#endif
