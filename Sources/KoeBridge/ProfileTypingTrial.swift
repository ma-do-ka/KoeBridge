#if os(macOS)
import SwiftUI
import KoeBridgeCore

struct ProfileTypingTrial: View {
    @Binding var profile: AppProfile
    @State private var draft = ""
    @State private var preset = ProfileTypingPreset.tidy

    var body: some View {
        let id = profile.id
        DisclosureGroup("このアプリ用の句読点テンプレートを試す") {
            VStack(alignment: .leading, spacing: 8) {
                Text("この欄で句読点だけを試します。音声認識・他の整形・入力先への送信は行いません。")
                Picker("テンプレート", selection: $preset) {
                    ForEach(ProfileTypingPreset.allCases) { item in Text(item.title).tag(item) }
                }
                TextField("試し打ち（例：変更点について。は）", text: $draft)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("このアプリ用の試し打ち")
                if let result = preset.preview(draft) {
                    Text(verbatim: result).textSelection(.enabled)
                    Button("このアプリの句読点設定だけに反映") {
                        guard let changed = preset.applying(to: profile, id: id) else { return }
                        profile = changed
                    }.disabled(profile.textContextCheckEnabled == (preset == .tidy) || !profile.isEnabled || profile.bundleIdentifier.isEmpty)
                     .accessibilityHint("認識方法や全体設定は変更しません。下の句読点設定で元に戻せます。")
                    if profile.textContextCheckEnabled == (preset == .tidy) {
                        Text("この設定は選択済みです。")
                    }
                } else {
                    Text("空白だけでない4,096バイト以内の例文を入力してください。")
                }
                if !profile.isEnabled { Text("このプロファイルは無効です。試し打ちのみ確認できます。") }
            }.padding(.top, 8)
        }
    }
}
#endif
