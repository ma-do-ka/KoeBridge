#if os(macOS)
import AppKit
import Accessibility
import SwiftUI
import KoeBridgeCore

/// Search input policy belongs to the settings window, not the global menu.
struct SettingsSearchCursor {
    static let minimumWindow = NSSize(width: 850, height: 610)
    private(set) var chosen: String?

    @MainActor static func composing(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func target(_ entries: [SettingsSearchEntry]) -> SettingsSearchEntry? {
        entries.first(where: { $0.id == chosen }) ?? entries.first
    }

    mutating func move(_ step: Int, in entries: [SettingsSearchEntry]) -> String {
        guard !entries.isEmpty else { chosen = nil; return "検索結果は0件です" }
        let index = entries.firstIndex(where: { $0.id == chosen }) ?? 0
        let requested = step == 0 ? 0 : index + (step > 0 ? 1 : -1)
        let position = min(entries.count - 1, max(0, requested))
        let entry = entries[position]
        chosen = entry.id
        let edge = requested < 0 ? "先頭です。" : (requested >= entries.count ? "最後です。" : "")
        return "\(edge)\(entries.count)件中\(position + 1)件目、\(entry.title)、\(entry.section.title)"
    }
}

/// The menu can open Settings before SwiftUI subscribes. Consume both paths
/// here so a request rejected during a lab alert cannot replay on appearance.
struct SettingsDestinationRequests: ViewModifier {
    @Binding var navigation: SettingsNavigation
    let developerToolsUnlocked: Bool
    var center: NotificationCenter = .default

    func body(content: Content) -> some View {
        content
            .onReceive(center.publisher(for: .settingsDestinationRequested)) {
                open($0.object as? String)
            }
            .onAppear { open(SettingsDestination.pending) }
    }

    private func open(_ id: String?) {
        guard let id, let entry = SettingsSearchCatalog.entries.first(where: { $0.id == id }) else { return }
        SettingsDestination.pending = nil
        focus(entry)
    }

    func focus(_ entry: SettingsSearchEntry) {
        guard !AVistaModal.isPresented,
              entry.section.isAvailable(developerToolsUnlocked: developerToolsUnlocked) else { return }
        navigation.focus(entry)
    }
}

/// Owns navigation and window-lived drafts; page views receive their actual
/// settings dependencies and bindings explicitly.
struct SettingsView: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var guide: PermissionGuide
    @StateObject private var loginItem = LoginItemManager()
    @ObservedObject private var updater = KoeBridgeUpdateManager.shared
    @Environment(\.colorScheme) private var colorScheme

    private var dark: Bool { colorScheme == .dark }
    private var pageBackground: Color {
        dark ? Color(red: 0.079, green: 0.083, blue: 0.107)
             : Color(red: 0.955, green: 0.962, blue: 0.975)
    }
    private var sidebarBackground: Color {
        dark ? Color(red: 0.117, green: 0.120, blue: 0.145)
             : Color(red: 0.916, green: 0.932, blue: 0.955)
    }
    @AppStorage("diagnosticsEnabled") private var diagnosticsEnabled = false
    // Hidden in every build until the Konami command is entered in this window.
    @AppStorage(DeveloperToolsUnlockStore.defaultsKey) private var developerToolsUnlocked = false
    @AppStorage("localDiagnosticsEnabled") private var localDiagnosticsEnabled = true
    @StateObject private var presetEditor = TransformPresetEditorState()
    @StateObject private var benchRecorder: BenchRecordingCoordinator
    @State private var apiKeyDraft = ""
    @State private var apiKeyNotice = ""
    @State private var amiVoiceKeyDraft = ""
    @State private var amiVoiceKeyNotice = ""
    @State private var logNotice = ""
    @State private var counterNotice = ""
    @State private var confirmDeleteLog = false
    @State private var confirmDeleteCounters = false
    @State private var confirmDeleteKey = false
    @State private var confirmDeleteAmiVoiceKey = false
    @State private var navigation = SettingsNavigation()
    @State private var searchText = ""
    @State private var recentSettings = RecentlyOpenedSettings()
    @State private var searchCursor = SettingsSearchCursor()
    @FocusState private var searchFocused: Bool
    @State private var generalPermissionCheckedAt: Date?

    init(controller: VoiceController, guide: PermissionGuide) {
        self.controller = controller
        self.guide = guide
        _benchRecorder = StateObject(wrappedValue: BenchRecordingCoordinator(controller: controller))
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 247)
                .background(sidebarBackground)
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack(spacing: 0) {
                        Button { if !AVistaModal.isPresented { navigation.back() } } label: {
                            Image(systemName: "chevron.left")
                                .frame(width: 28, height: 28)
                        }
                        .disabled(!navigation.canGoBack)
                        .help("前の設定画面へ戻る")
                        Divider().frame(height: 18)
                        Button { if !AVistaModal.isPresented { navigation.forward() } } label: {
                            Image(systemName: "chevron.right")
                                .frame(width: 28, height: 28)
                        }
                        .disabled(!navigation.canGoForward)
                        .help("次の設定画面へ進む")
                    }
                    .buttonStyle(.borderless)
                    Text(navigation.selected.title)
                        .font(.headline)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                Divider()
                settingsPageHeading
                    .padding(.horizontal, 24)
                    .padding(.top, 22)
                    .padding(.bottom, 8)
                displayedPage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(pageBackground)
        }
        .groupBoxStyle(ContrastSettingsGroupBoxStyle(dark: dark))
        // NSWindow owns the minimum *frame*, including its title bar.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("診断ログをすべて削除しますか？", isPresented: $confirmDeleteLog) {
            Button("削除", role: .destructive) {
                do {
                    try DiagnosticLog.deleteExistingFiles()
                    logNotice = "動作記録を削除しました"
                } catch {
                    DiagnosticLog.record(DiagnosticLogPolicy.failure("diagnostic log deletion failed", error: error))
                    logNotice = UserFacingErrorMessage.message(for: error, operation: "動作記録の削除")
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("対象：KoeBridge.log と KoeBridge-mic.log、および両方の番号付き世代ファイル。履歴・利用統計・保存音声・設定は変更しません。削除は取り消せません。")
        }
        .alert("集計データをすべて削除しますか？", isPresented: $confirmDeleteCounters) {
            Button("削除", role: .destructive) {
                do {
                    try LocalDiagnostics.deleteAll()
                    counterNotice = "集計データを削除しました"
                } catch {
                    counterNotice = UserFacingErrorMessage.message(for: error, operation: "集計データの削除")
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("対象：local-diagnostics.json（このMac内の回数・分類の集計のみ）。履歴・利用統計・保存音声・動作記録・設定は変更しません。削除は取り消せません。")
        }
        .alert("Gemini APIキーを削除しますか？", isPresented: $confirmDeleteKey) {
            Button("削除", role: .destructive) {
                do {
                    try controller.deleteKey()
                    apiKeyDraft = ""
                    apiKeyNotice = "APIキーを削除しました"
                } catch {
                    DiagnosticLog.record(DiagnosticLogPolicy.failure("API key deletion failed", error: error))
                    let mappedError: Error
                    if let keyError = error as? KeychainStore.KeyError, case .security(let status) = keyError {
                        mappedError = NSError(domain: NSOSStatusErrorDomain, code: Int(status))
                    } else { mappedError = error }
                    apiKeyNotice = UserFacingErrorMessage.message(for: mappedError, operation: "APIキーの削除")
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("macOSのキーチェーン内に保存したKoeBridge用APIキーを削除します。")
        }
        .alert("AmiVoice APIキーを削除しますか？", isPresented: $confirmDeleteAmiVoiceKey) {
            Button("削除", role: .destructive) {
                do {
                    try controller.deleteAmiVoiceKey()
                    amiVoiceKeyDraft = ""
                    amiVoiceKeyNotice = "APIキーを削除しました"
                } catch {
                    DiagnosticLog.record(DiagnosticLogPolicy.failure("AmiVoice API key deletion failed", error: error))
                    let mappedError: Error
                    if let keyError = error as? KeychainStore.KeyError, case .security(let status) = keyError {
                        mappedError = NSError(domain: NSOSStatusErrorDomain, code: Int(status))
                    } else { mappedError = error }
                    amiVoiceKeyNotice = UserFacingErrorMessage.message(for: mappedError, operation: "APIキーの削除")
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("macOSのキーチェーン内に保存したKoeBridge用AmiVoice APIキーを削除します。")
        }
        .modifier(destinations)
        .onAppear { scheduleUpdatePage(updater.requestedUpdatePage) }
        .onReceive(updater.$requestedUpdatePage) { scheduleUpdatePage($0) }
        .onChange(of: developerToolsUnlocked) { _, unlocked in
            guard !unlocked else { return }
            // A page that is about to disappear must not keep capturing audio
            // without any visible controls.
            DeveloperToolsRelockAction.cancelRecordingIfActive(benchRecorder)
            RecordingMode.shared.relock()
            // Re-locking hides the page even while it is open and strips it
            // from Back/Forward history, not just from the selection.
            navigation.pruneUnavailable(
                { $0.isAvailable(developerToolsUnlocked: false) },
                fallback: .voice)
        }
    }

    private var settingsPageHeading: some View {
        HStack(spacing: 15) {
            SettingsCategoryIcon(section: navigation.selected, size: 62)
            VStack(alignment: .leading, spacing: 5) {
                Text(navigation.selected.title)
                    .font(.system(size: 23, weight: .semibold))
                Text(navigation.selected.pageDescription)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var matches: [SettingsSearchEntry] {
        SettingsSearchCatalog.find(searchText, developerToolsUnlocked: developerToolsUnlocked)
    }

    private var composing: Bool {
        SettingsSearchCursor.composing(NSApp.keyWindow?.firstResponder)
    }

    private func announce(_ message: String) {
        if NSWorkspace.shared.isVoiceOverEnabled {
            AccessibilityNotification.Announcement(message).post()
        }
    }

    private func moveSearch(_ step: Int) -> KeyPress.Result {
        guard !composing, !searchText.allSatisfy(\.isWhitespace) else { return .ignored }
        announce(searchCursor.move(step, in: matches))
        return .handled
    }

    private func rememberSearchDestination(_ entry: SettingsSearchEntry) {
        guard !AVistaModal.isPresented, !composing,
              entry.section.isAvailable(developerToolsUnlocked: developerToolsUnlocked) else { return }
        searchFocused = false
        searchText = ""
        destinations.focus(entry)
        recentSettings.remember(entry.id)
    }

    private var searchField: some View {
        TextField("設定を検索", text: $searchText)
            .textFieldStyle(.plain)
            .focused($searchFocused)
            .accessibilityLabel("設定を検索")
            .accessibilityHint("上下で選択、Returnで開く、Escで検索を終了")
            .onChange(of: searchFocused) { _, focused in
                if focused { navigation.select(navigation.selected) }
            }
            .onChange(of: searchText) { _, query in
                searchCursor = SettingsSearchCursor()
                if !composing, !query.allSatisfy(\.isWhitespace) {
                    announce(searchCursor.move(0, in: matches))
                }
            }
            .onKeyPress(.downArrow) { moveSearch(1) }
            .onKeyPress(.upArrow) { moveSearch(-1) }
            .onKeyPress(.return) {
                guard !composing else { return .ignored }
                guard let item = searchCursor.target(matches) else { return moveSearch(0) }
                rememberSearchDestination(item)
                return .handled
            }
            .onKeyPress(.escape) {
                guard !composing, !searchText.isEmpty else { return .ignored }
                searchText = ""
                return .handled
            }
    }

    private var recentMenu: some View {
        Menu("最近開いた設定") {
            if recentSettings.entries.isEmpty {
                Text("検索から開いた項目がここに並びます")
            } else {
                ForEach(recentSettings.entries) { entry in
                    Button {
                        rememberSearchDestination(entry)
                    } label: {
                        let title = entry.title + "（" + entry.section.title + "）"
                        if navigation.focusRequest?.id == entry.id {
                            Label(title + "・選択中", systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
                Divider()
                Button("この一覧を消す") { recentSettings.clear() }
            }
        }
        .accessibilityHint("この画面で検索から開いた設定を最大4件表示します。検索語は保存しません")
        .padding(.horizontal, 14)
    }

    private func go(_ section: SettingsSection) {
        guard !AVistaModal.isPresented,
              section.isAvailable(developerToolsUnlocked: developerToolsUnlocked) else { return }
        navigation.select(section)
    }

    private var destinations: SettingsDestinationRequests {
        SettingsDestinationRequests(navigation: $navigation, developerToolsUnlocked: developerToolsUnlocked)
    }

    private func scheduleUpdatePage(_ request: Int) {
        guard request > 0 else { return }
        // @Published sends in willSet. Check both receipt and deferred delivery.
        let blocked = AVistaModal.isPresented
        Task { @MainActor in
            guard updater.requestedUpdatePage == request else { return }
            defer { updater.consumedUpdatePageRequest() }
            guard !blocked, !AVistaModal.isPresented,
                  let target = SettingsSearchCatalog.entries.first(where: { $0.id == "updates" }) else { return }
            searchText = ""
            destinations.focus(target)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Group {
                    if let iconURL = Bundle.main.url(forResource: "KoeBridge_AppIcon", withExtension: "icns"),
                       let iconImage = NSImage(contentsOf: iconURL) {
                        Image(nsImage: iconImage)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                    } else {
                        Image(systemName: "waveform")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("KoeBridge")
                        .font(.system(size: 17, weight: .bold))
                    Text("設定")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 15)
            .padding(.top, 24)
            .padding(.bottom, 20)

            HStack(spacing: 8) {
                Button {
                    guard !composing else { return }
                    navigation.select(navigation.selected)
                    searchFocused = true
                } label: {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel("検索欄に移動")
                .help("設定を検索（⌘F）")
                searchField
                if !searchText.isEmpty {
                    Button {
                        guard !composing else { return }
                        searchText = ""
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("検索をクリア")
                }
            }
            .padding(9)
            .background(dark ? Color(red: 0.185, green: 0.19, blue: 0.225)
                             : Color.white,
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(dark ? Color.white.opacity(0.10)
                                       : Color.black.opacity(0.07))
            }
            .padding(.horizontal, 13)
            .padding(.bottom, 18)

            ScrollViewReader { proxy in
                SettingsIndicatedScrollView {
                    VStack(alignment: .leading, spacing: 17) {
                        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            recentMenu
                            sidebarGroup("基本", pages: [.general, .voice, .gemini, .amivoice, .shortcuts, .profiles])
                            Divider().padding(.horizontal, 16)
                            sidebarGroup("データと安全", pages: [.history, .permissions])
                            Divider().padding(.horizontal, 16)
                            sidebarGroup("サポート", pages: [.about])
                            if developerToolsUnlocked {
                                Divider().padding(.horizontal, 16)
                                sidebarGroup("開発ツール", pages: [.bench, .avista])
                                Button("記録モード") { RecordingMode.shared.show() }.padding(.horizontal, 16)
                            }
                        } else {
                            let results = matches
                            Text("検索結果 \(results.count)件")
                                .accessibilityAddTraits(.isHeader)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 18)
                            if results.isEmpty {
                                Text("一致する設定がありません")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 16)
                            } else {
                                ForEach(results) { result in
                                    let selected = searchCursor.target(results)?.id == result.id
                                    Button {
                                        rememberSearchDestination(result)
                                    } label: {
                                        HStack(spacing: 10) {
                                            SettingsCategoryIcon(section: result.section, size: 27)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(result.title).font(.subheadline)
                                                    .fixedSize(horizontal: false, vertical: true)
                                                Text(result.section.title)
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 7)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .id(result.id)
                                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                                    .accessibilityLabel("\(result.title)、\(result.section.title)を開く")
                                }
                            }
                        }
                    }
                    .padding(.bottom, 20)
                }
                .onChange(of: searchCursor.chosen) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func sidebarGroup(_ title: String, pages: [SettingsSection]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.bottom, 3)
            ForEach(pages, id: \.self) { page in
                Button { go(page) } label: {
                    HStack(spacing: 12) {
                        SettingsCategoryIcon(section: page, size: 34)
                        Text(page.title)
                            .font(.system(size: 14, weight: navigation.selected == page ? .semibold : .regular))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .foregroundStyle(navigation.selected == page && dark ? Color.white : Color.primary)
                    .background(
                        navigation.selected == page
                            ? (dark ? Color(red: 0.13, green: 0.28, blue: 0.50)
                                    : Color(red: 0.77, green: 0.86, blue: 0.99))
                            : Color.clear,
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(navigation.selected == page
                                          ? Color.blue.opacity(dark ? 0.54 : 0.23)
                                          : Color.clear, lineWidth: 1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(page.title)を開く")
                .accessibilityAddTraits(navigation.selected == page ? [.isSelected] : [])
                .padding(.horizontal, 10)
            }
        }
    }

    @ViewBuilder private var displayedPage: some View {
        switch navigation.selected {
        case .general:
            SettingsGeneralPage(
                controller: controller, guide: guide, loginItem: loginItem, updater: updater,
                generalPermissionCheckedAt: $generalPermissionCheckedAt,
                focusRequest: navigation.focusRequest, navigate: go
            )
        case .voice:
            SettingsVoicePage(controller: controller, focusRequest: navigation.focusRequest)
        case .gemini:
            SettingsGeminiPage(
                controller: controller, presetEditor: presetEditor, apiKeyDraft: $apiKeyDraft, apiKeyNotice: $apiKeyNotice,
                focusRequest: navigation.focusRequest, requestKeyDeletion: { confirmDeleteKey = true }
            )
        case .amivoice:
            SettingsAmiVoicePage(
                controller: controller, apiKeyDraft: $amiVoiceKeyDraft, apiKeyNotice: $amiVoiceKeyNotice,
                focusRequest: navigation.focusRequest, requestKeyDeletion: { confirmDeleteAmiVoiceKey = true },
                navigateToTerms: {
                    if let entry = SettingsSearchCatalog.entries.first(where: { $0.id == "words" }) {
                        destinations.focus(entry)
                    }
                }
            )
        case .shortcuts:
            SettingsShortcutsPage(controller: controller, focusRequest: navigation.focusRequest)
        case .profiles:
            SettingsPageScrollView(section: .profiles, focusRequest: navigation.focusRequest) {
                SettingsAppProfilesPage(controller: controller).settingsTarget("app-profiles").padding(18)
            }
        case .history:
            SettingsPrivacyPage(
                controller: controller, historyCount: controller.savedHistoryCount, diagnosticsEnabled: $diagnosticsEnabled,
                localDiagnosticsEnabled: $localDiagnosticsEnabled,
                logNotice: logNotice, counterNotice: counterNotice, focusRequest: navigation.focusRequest,
                showHistory: { controller.onShowHistory?() },
                requestLogDeletion: { confirmDeleteLog = true },
                requestCounterDeletion: { confirmDeleteCounters = true }
            )
        case .permissions:
            SettingsPermissionsPage(
                guide: guide, focusRequest: navigation.focusRequest,
                showPermissions: { controller.onShowPermissions?() }
            )
        case .about:
            SettingsAboutPage(updater: updater, focusRequest: navigation.focusRequest, shortcutLabel: controller.shortcutChoice.label, navigate: go)
        case .avista:
            if developerToolsUnlocked {
                SettingsAVistaPage(controller: controller)
            }
        case .bench:
            SettingsBenchRecordingPage(controller: controller, coordinator: benchRecorder, focusRequest: navigation.focusRequest)
        }
    }
}

/// Re-locking the developer tools hides the bench page, so an in-flight
/// capture must stop with it instead of recording invisibly.
@MainActor
enum DeveloperToolsRelockAction {
    /// Cancels only a session that can still be running; `.stopping` already
    /// owns its completion and `.idle` has nothing to stop.
    @discardableResult
    static func cancelRecordingIfActive(_ recorder: BenchRecordingCoordinator) -> Bool {
        switch recorder.state {
        case .preparing, .recording:
            recorder.cancelRecording(reason: "開発ツールが再ロックされたため、ベンチ録音を中止しました。")
            return true
        case .idle, .stopping:
            return false
        }
    }
}

struct CorruptSettingsNotice: View {
    let reset: () -> Void
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading) {
            Text("この一覧を読み込めません。元のデータを保持し、編集を停止しています。")
            Button("この一覧を初期化…", role: .destructive) { confirming = true }
        }
        .alert("この一覧を初期化しますか？", isPresented: $confirming) {
            Button("初期化", role: .destructive, action: reset)
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("この一覧に保存されているすべての項目を削除します。取り消せません。")
        }
    }
}
#endif
