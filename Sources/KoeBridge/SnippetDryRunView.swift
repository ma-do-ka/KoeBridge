#if os(macOS)
import SwiftUI
import KoeBridgeCore

struct SnippetDryRunView: View {
    let rules: [SnippetRule]
    @State private var input = ""
    @State private var sample = ""
    @State private var result: SnippetDryRun.Result?

    var body: some View {
        DisclosureGroup("日付・時刻・クリップボード変数のプレビュー") {
            VStack(alignment: .leading, spacing: 8) {
                Text("このMacの現在日時と、下の仮の値を使います。本物のクリップボードは読みません。")
                TextField("呼び出す言葉を含む例文", text: $input)
                    .accessibilityLabel("試す文章")
                TextField("クリップボードの仮の値（空欄でも可）", text: $sample)
                    .accessibilityLabel("クリップボードに見立てる例文")
                Button("今の設定で展開") {
                    result = SnippetDryRun.preview(input, with: rules, sample: sample, at: Date())
                }
                if let result {
                    switch result {
                    case .missing: Text("呼び出す言葉を登録し、例文を入力してください。")
                    case .tooLong: Text("例文と仮の値は各4,096バイト以内です。展開後の定型文も短くして再試行してください。")
                    case .shown(let text):
                        Text(text.isEmpty ? "展開結果は空です。" : "展開結果（未入力）").font(.headline)
                        Text(verbatim: text).textSelection(.enabled)
                    }
                }
            }.padding(.top, 8).textFieldStyle(.roundedBorder)
        }
        .onChange(of: input) { result = nil }
        .onChange(of: sample) { result = nil }
        .onChange(of: rules) { result = nil }
    }
}
#endif
