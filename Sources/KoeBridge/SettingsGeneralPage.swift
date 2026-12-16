#if os(macOS)
import AppKit
import AVFoundation
import Speech
import SwiftUI
import KoeBridgeCore

/// Status and startup only; preference editors have one owning page.
struct SettingsGeneralPage: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var guide: PermissionGuide
    @ObservedObject var loginItem: LoginItemManager
    @ObservedObject var updater: KoeBridgeUpdateManager
    @Binding var generalPermissionCheckedAt: Date?
    let focusRequest: SettingsFocusRequest?
    let navigate: (SettingsSection) -> Void

    var body: some View {
        SettingsPageScrollView(section: .general, focusRequest: focusRequest) {
            VStack(alignment: .leading, spacing: 18) {
                generalReadinessCard
                    .settingsTarget("general")
                GroupBox {
                    VStack(alignment: .leading, spacing: 9) {
                        SettingsRow("ログイン時に自動起動",
                                    description: "ONでKoeBridgeをmacOSのログイン項目に登録します。OS側の承認が必要な場合は、システム設定でユーザーが許可してください。",
                                    icon: "power") {
                            Toggle("ログイン時に自動起動",
                                   isOn: Binding(
                                    get: { loginItem.isRequested },
                                    set: { loginItem.setRequested($0) }
                                   ))
                                .settingsControlFocus("launchAtLogin").labelsHidden()
                                .toggleStyle(.switch)
                                .disabled(!loginItem.canChange)
                        }
                        .settingsTarget("launchAtLogin")
                        Divider()
                        HStack(spacing: 10) {
                            Label("ログイン項目：\(loginItem.statusLabel)",
                                  systemImage: loginItem.isActive ? "checkmark.circle.fill" : "info.circle")
                                .font(.caption)
                                .foregroundStyle(loginItem.isActive ? Color.green : Color.secondary)
                            Spacer()
                            Button("状態を再確認") { loginItem.refresh() }
                                .controlSize(.small)
                            if loginItem.needsSystemSettings {
                                Button("ログイン項目を開く") { loginItem.openSystemSettings() }
                                    .controlSize(.small)
                            }
                        }
                        if loginItem.shouldShowManualAddHelp {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("macOSがKoeBridgeを自動登録できなかったため、手動での追加が必要です。")
                                Text("「ログイン項目を開く」でmacOSの設定を表示し、KoeBridge.appを追加・許可してください。")
                                Button("KoeBridge.appをFinderで表示") {
                                    loginItem.revealAppInFinder()
                                }
                                .controlSize(.small)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !loginItem.message.isEmpty {
                            Text(loginItem.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(8)
                } label: {
                    Label("起動と常駐", systemImage: "power")
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("録音キーを押してからマイクが使えるまでと、録音停止から入力処理が終わるまでの実測時間を表示します。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(alignment: .center) {
                            Label("録音開始まで", systemImage: "mic")
                            Spacer()
                            Text(controller.lastStartupSeconds.map { String(format: "%.2f秒", $0) } ?? "未計測")
                                .monospacedDigit()
                        }
                        .frame(minHeight: 34)
                        Divider()
                        HStack(alignment: .center) {
                            Label("録音停止から入力処理完了まで", systemImage: "arrow.up.circle")
                            Spacer()
                            Text(controller.lastStopToInputSeconds.map { String(format: "%.2f秒", $0) } ?? "未計測")
                                .monospacedDigit()
                        }
                        .frame(minHeight: 34)
                        Button("音声入力の設定") { navigate(.voice) }.settingsControlFocus("timings")
                        Text("端末や接続環境により変動します。入力イベント送信後の確認待ち時間を含みます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                } label: {
                    Label("直近の処理時間", systemImage: "speedometer")
                }.settingsTarget("timings")

            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            loginItem.refresh()
            guide.refresh()
            updater.checkIfDue()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
            guide.refresh()
        }
    }

    private var engineStatus: FirstRunChecklist.Engine {
        func status(_ registration: KeychainStore.Registration) -> FirstRunChecklist.Key {
            switch registration {
            case .registered: return .registered
            case .missing: return .missing
            case .unavailable: return .unavailable
            }
        }
        switch controller.requestedMode {
        case .gemini: return .gemini(status(controller.keyRegistration(.gemini)))
        case .amivoice: return .amiVoice(status(controller.keyRegistration(.amivoice)))
        case .local:
            if #unavailable(macOS 26) {
                return .apple(needsSpeechPermission: SFSpeechRecognizer.authorizationStatus() != .authorized)
            }
            return .apple(needsSpeechPermission: false)
        }
    }

    private var generalReadinessCard: some View {
        let steps = FirstRunChecklist.steps(
            engine: engineStatus, mic: guide.microphoneStatus.rawValue,
            requesting: guide.microphoneRequestInProgress, autoPaste: controller.automaticPaste,
            accessibility: guide.accessibilityGranted, post: guide.postEventGranted)
        let outstanding = steps.filter { $0.state == .action || $0.state == .pending }.count
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text(outstanding == 0 ? "基本設定の不足はありません。接続・録音・挿入は未テストです。" :
                     "要確認・確認中：\(outstanding)件。変更したら「一般」に戻って確認できます。")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
                Button("許可状態を再確認") {
                    guide.refreshFromSettings()
                    generalPermissionCheckedAt = Date()
                }
                .settingsControlFocus("general")
                .disabled(guide.microphoneRequestInProgress)
                .accessibilityHint("macOSの許可状態を読み直します。新しい許可は求めません")
                if let checked = generalPermissionCheckedAt {
                    Text("前回の再確認：\(checked.formatted(date: .omitted, time: .standard))")
                        .font(.callout)
                }
                ForEach(steps) { step in
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Label(step.text, systemImage: symbol(step.state))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(Text(step.text))
                        if step.state != .pending {
                            Button(step.action) {
                                NotificationCenter.default.post(name: .settingsDestinationRequested, object: step.id)
                            }
                            .accessibilityHint("設定項目へ移動します。許可の要求や設定の変更はしません")
                        }
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("初回セットアップと権限の確認", systemImage: "checkmark.shield")
        }
    }

    private func symbol(_ state: FirstRunChecklist.State) -> String {
        switch state {
        case .checked: return "checkmark.circle"
        case .optional: return "info.circle"
        case .action: return "exclamationmark.circle"
        case .pending: return "clock"
        }
    }
}
#endif
