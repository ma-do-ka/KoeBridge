#if os(macOS)
import AppKit
import SwiftUI
import KoeBridgeCore

/// Dedicated app-profile page; optional overrides keep their inherit semantics.
struct SettingsAppProfilesPage: View {
    @ObservedObject var controller: VoiceController
    @State private var expandedProfile: UUID?
    @State private var selectedBundle = ""
    @State private var manualBundle = ""
    @State private var runningApps: [RunningApp] = []

    private struct RunningApp: Identifiable {
        let id: String
        let name: String
    }

    private func refreshApps() {
        var seen = Set<String>()
        runningApps = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                  seen.insert(id).inserted else { return nil }
            return RunningApp(id: id, name: app.localizedName ?? id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var bundleToAdd: String {
        let manual = manualBundle.trimmingCharacters(in: .whitespacesAndNewlines)
        return manual.isEmpty ? selectedBundle : manual
    }

    private func addProfile() {
        let bundle = bundleToAdd
        guard !bundle.isEmpty else { return }
        let isManualEntry = !manualBundle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let index = AppProfileResolver.existingForAddition(bundle, manuallyEntered: isManualEntry,
                                                             profiles: controller.appProfiles) {
            if controller.appProfiles[index].bundleIdentifier != bundle {
                controller.appProfiles[index].bundleIdentifier = bundle
                guard !controller.appProfilesSaveFailed else { return }
            }
            expandedProfile = controller.appProfiles[index].id
        } else {
            let profile = AppProfile(bundleIdentifier: bundle,
                displayName: runningApps.first(where: { $0.id == bundle })?.name ?? bundle)
            controller.appProfiles.append(profile)
            guard !controller.appProfilesSaveFailed else { return }
            expandedProfile = profile.id
        }
        selectedBundle = ""
        manualBundle = ""
    }

    var body: some View {
        GroupBox {
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 12) {
                    Picker("起動中のアプリ", selection: $selectedBundle) {
                        Text("アプリを選択").tag("")
                        ForEach(runningApps) { app in Text(app.name).tag(app.id) }
                    }
                    .settingsControlFocus("app-profiles")
                    if controller.appProfilesSaveFailed {
                        Text("設定を保存できませんでした。一覧を確認して再試行してください。")
                            .font(.caption).foregroundStyle(.red)
                    }
                    if controller.appProfilesStore.state == .corrupt {
                        CorruptSettingsNotice(reset: controller.resetAppProfiles)
                    } else if controller.appProfiles.isEmpty {
                        Text("プロファイルはまだありません。よく使うアプリごとに、エンジンや文体を切り替えられます。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach($controller.appProfiles) { $profile in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Toggle("有効", isOn: $profile.isEnabled)
                                    .toggleStyle(.switch).fixedSize()
                                    .accessibilityLabel("プロファイル「\(profile.displayName)」を有効にする")
                                Button {
                                    expandedProfile = expandedProfile == profile.id ? nil : profile.id
                                } label: {
                                    Label(profile.displayName, systemImage: expandedProfile == profile.id ? "chevron.down" : "chevron.right")
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("プロファイル「\(profile.displayName)」を編集")
                                Spacer()
                                Button(role: .destructive) {
                                    controller.appProfiles.removeAll { $0.id == profile.id }
                                    if !controller.appProfilesSaveFailed, expandedProfile == profile.id { expandedProfile = nil }
                                } label: { Image(systemName: "trash") }
                                .help("このプロファイルを削除")
                                .accessibilityLabel("プロファイル「\(profile.displayName)」を削除")
                            }
                            Text(profile.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                            if expandedProfile == profile.id {
                                AppProfileFields(profile: $profile)
                            }
                            Divider()
                        }
                        .id(profile.id)
                    }
                    HStack {
                        TextField("またはバンドルIDを入力（例：com.apple.TextEdit）", text: $manualBundle)
                            .textFieldStyle(.roundedBorder)
                        Button("一覧を更新") { refreshApps() }
                    }
                    Button {
                        addProfile()
                        if let id = expandedProfile {
                            DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) }
                        }
                    } label: { Label("プロファイルを追加", systemImage: "plus") }
                    .disabled(bundleToAdd.isEmpty || controller.appProfilesStore.state == .corrupt)
                    Text("プロファイルのあるアプリで録音すると、そのアプリ専用の設定が自動で適用されます。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } label: {
            Label("アプリ別プロファイル", systemImage: "app.badge")
        }
        .onAppear { refreshApps() }
    }
}

private struct AppProfileFields: View {
    @Binding var profile: AppProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("表示名", text: $profile.displayName)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("プロファイル「\(profile.displayName)」の表示名")
            Picker("エンジン", selection: $profile.engine) {
                Text("グローバルに従う").tag(nil as String?)
                Text("Gemini").tag(Optional("gemini"))
                Text("AmiVoice").tag(Optional("amivoice"))
                Text("Apple").tag(Optional("local"))
            }
            .accessibilityLabel("プロファイル「\(profile.displayName)」のエンジン")
            Picker("文体", selection: $profile.style) {
                Text("グローバルに従う").tag(nil as String?)
                Text("そのまま").tag(Optional("verbatim"))
                Text("読みやすく").tag(Optional("readable"))
                Text("エージェント").tag(Optional("agent"))
            }
            .accessibilityLabel("プロファイル「\(profile.displayName)」の文体")
            Text("追加の用語（1行に1語）").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $profile.additionalVocabulary)
                .frame(minHeight: 72, maxHeight: 120)
                .border(Color.secondary.opacity(0.25))
                .accessibilityLabel("プロファイル「\(profile.displayName)」の追加の用語")
            Text("追加の用語は、グローバルの登録用語がオフでも使用します。用語の補助はGeminiとAmiVoice（E2E）で、文体はGeminiで使用します。")
                .font(.caption).foregroundStyle(.secondary)
            ProfileOverridePicker(title: "登録した用語を使う", selection: $profile.registeredVocabularyEnabled)
                .accessibilityLabel("プロファイル「\(profile.displayName)」の登録した用語を使う")
            ProfileOverridePicker(title: "開発・ITの用語を使う", selection: $profile.topicVocabularyEnabled)
                .accessibilityLabel("プロファイル「\(profile.displayName)」の開発・ITの用語を使う")
            ProfileTypingTrial(profile: $profile).id(profile.id)
            ProfileOverridePicker(title: "Mac内の句読点整理", selection: $profile.textContextCheckEnabled)
                .accessibilityLabel("プロファイル「\(profile.displayName)」のMac内の句読点整理")
            ProfileOverridePicker(title: "音声の再チェック", selection: $profile.audioRecheckEnabled)
                .accessibilityLabel("プロファイル「\(profile.displayName)」の音声の再チェック")
            ProfileOverridePicker(title: "音声を毎回再チェック", selection: $profile.audioRecheckAlways)
                .accessibilityLabel("プロファイル「\(profile.displayName)」の音声を毎回再チェック")
            Text("「音声を毎回再チェック」がオフの場合は、疑わしい箇所があるときだけ再チェックします。")
                .font(.caption).foregroundStyle(.secondary)
            ProfileOverridePicker(title: "後処理", selection: $profile.postProcessEnabled)
                .accessibilityLabel("プロファイル「\(profile.displayName)」の後処理")
            Picker("後処理のモード", selection: $profile.postProcessMode) {
                Text("グローバルに従う").tag(nil as String?)
                ForEach(PostProcessingMode.allCases, id: \.rawValue) { mode in
                    Text(mode.label).tag(Optional(mode.rawValue))
                }
            }
            .accessibilityLabel("プロファイル「\(profile.displayName)」の後処理のモード")
        }
        .pickerStyle(.menu)
    }
}

private struct ProfileOverridePicker: View {
    let title: String
    @Binding var selection: Bool?

    var body: some View {
        Picker(title, selection: $selection) {
            Text("グローバルに従う").tag(nil as Bool?)
            Text("オン").tag(Optional(true))
            Text("オフ").tag(Optional(false))
        }
    }
}
#endif
