#if os(macOS)
import SwiftUI
import AppKit
import AVFoundation
import KoeBridgeCore

struct SettingsAVistaPage: View {
    @ObservedObject var controller: VoiceController
    @StateObject private var lab = AVistaLab.shared
    @AppStorage(DiagnosticLog.preferenceKey) private var diagnosticsEnabled = false

    var body: some View {
        SettingsPageScrollView(section: .avista, focusRequest: nil) {
            VStack(alignment: .leading, spacing: 16) {
                if lab.phase == .connecting {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        status(lab.state.statusLabel())
                    }
                } else {
                    status(lab.phase.label)
                }
                Text("カメラはプレビュー開始後、マイクは録画操作後に使います。最長60秒。認識に失敗した録画は再認識のため一時保持し、成功・破棄・停止時に削除します。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                permissions
                Text(diagnosticsEnabled
                     ? "動作記録はオンです。処理段階・エラーの種類・所要時間をこのMacに記録します。"
                     : "診断するには「履歴とデータ」で「問題調査用の記録を残す」をオンにしてください。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if lab.configurable { configuration }
                if let h = lab.hello { connection(h) }
                if lab.canSelectCamera { cameraPicker }
                if let name = lab.activeCameraName {
                    LabeledContent("使用中のカメラ") { Text(verbatim: name).privacySensitive() }
                }
                if let mode = lab.frameRateMode {
                    frameRateStatus(mode).font(.caption).foregroundStyle(.secondary)
                }
                if let session = lab.session {
                    AVistaPreview(session: session)
                        .frame(maxWidth: .infinity).frame(height: 176)
                        .accessibilityLabel("カメラのプレビュー")
                }
                controls
                if lab.measurementFailed {
                    Label(AVistaFault.measurement.message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let result = lab.result { output(result) }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(AVistaWindowObserver())
        .onAppear { lab.appeared() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            lab.refreshPermissions()
        }
    }
    private var permissions: some View {
        GroupBox("機器の許可") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(AVistaInput.allCases, id: \.self) { input in
                    let status = lab.permissions[input] ?? input.permission
                    LabeledContent(input.name) {
                        Text(status.rawValue)
                        switch status {
                        case .undecided:
                            if input.hasUsageDescription {
                                Button("許可を求める") {
                                    Task { await lab.requestPermission(input) }
                                }
                                .disabled(lab.requestingAccess)
                                .accessibilityLabel("\(input.name)の許可を求める")
                            } else {
                                Text("利用説明のある検証版が必要です。")
                            }
                        case .denied:
                            Button("システム設定を開く") { lab.openSettings(input) }
                                .accessibilityLabel("\(input.name)のシステム設定を開く")
                        case .allowed:
                            Image(systemName: "checkmark.circle").accessibilityHidden(true)
                        }
                    }
                }
                if let settingsUnavailable = lab.settingsUnavailable {
                    Text("システム設定の「プライバシーとセキュリティ」から「\(settingsUnavailable.name)」を開いてください。")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(6)
        }
    }
    private var symbol: String {
        switch lab.phase {
        case .recording: return "record.circle.fill"
        case .failure, .retained: return "exclamationmark.triangle"
        case .result: return "checkmark.circle"
        default: return "video"
        }
    }
    private func status(_ label: String) -> some View {
        Label(label, systemImage: symbol)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("ラボの状態：\(label)")
    }
    private var configuration: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("選んだプログラムを起動し、一時ファイルへのアクセスを許可します。信頼できるローカル版だけを選んでください。")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Text("手動で選んだファイルのパスは次回も使います。別の設定に移ってもラボは続きます。設定を閉じるか最小化すると停止します。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LabeledContent("実行ファイル") {
                Text(lab.executable?.lastPathComponent ?? "未設定").lineLimit(1).truncationMode(.middle)
                Button("選択…") { lab.pick(binary: true) }.accessibilityLabel("実行ファイルを選択")
            }
            LabeledContent("モデルの設定") {
                Text(lab.manifest?.lastPathComponent ?? "未設定").lineLimit(1).truncationMode(.middle)
                Button("選択…") { lab.pick(binary: false) }.accessibilityLabel("モデルのmanifestを選択")
            }
            if lab.sidecarIsDefault {
                Text("既定フォルダから検出しました。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("固定リビジョン") {
                Text("\(String(AVistaSpec.revision.prefix(8))) / \(String(AVistaSpec.weights.prefix(8)))")
                    .monospacedDigit()
            }
            if let devices = lab.checkedDevices {
                Picker("処理する機器", selection: Binding(get: { lab.device }, set: lab.selectDevice)) {
                    ForEach(devices.choices, id: \.self) { choice in
                        Text(deviceName(choice)).tag(choice)
                    }
                }
            } else {
                LabeledContent("処理する機器") {
                    Text(deviceName(lab.device))
                    Button("利用可能な機器を確認") { lab.connect(checkDevicesOnly: true) }
                        .disabled(lab.executable == nil || lab.manifest == nil)
                }
                Text("機器の確認では認識プロセスを一度起動して停止します。自動で使う場合は確認を省略できます。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("測定モード（音声と測定情報を保存）", isOn: $lab.measurementMode)
                .disabled(!lab.configurable)
            Text("失敗時も音声と初回のエラーコードが測定フォルダに残ります。再認識は別の録画として数えません。映像と認識本文は保存しません。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func deviceName(_ device: String) -> String {
        switch device {
        case "auto": return "自動（CPU）"
        case "mps": return "MPS（未対応の処理はCPUを使用）"
        default: return device.uppercased()
        }
    }
    private func connection(_ h: AVistaHello) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("処理する機器", value: deviceName(lab.device))
            Text("AVista Base · \(h.sidecar_version) · \(String(h.model_revision.prefix(8))) · オフライン")
                .font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
            if !lab.didRecognize {
                Text("接続を確認しました。初回の認識時にモデルを読み込みます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("機器を変更するには、ラボを停止してから再接続してください。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var cameraPicker: some View {
        HStack {
            if let selected = lab.cameras.selected {
                Picker("使用するカメラ", selection: Binding(get: { selected.id }, set: lab.selectCamera)) {
                    ForEach(lab.cameras.choices) { camera in
                        Text(verbatim: camera.name + (camera.isContinuity ? "（連携カメラ）" : "")).tag(camera.id)
                    }
                }
                .privacySensitive()
            } else {
                Text("カメラが見つかりません。接続と許可を確認してください。")
            }
            Button("再検出") { lab.refreshCameras() }
                .accessibilityLabel("カメラを再検出")
        }
        .onAppear { lab.refreshCameras() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)
            .merge(with: NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
            .receive(on: RunLoop.main)) { notification in
                if (notification.object as? AVCaptureDevice)?.hasMediaType(.video) == true { lab.refreshCameras() }
            }
    }
    private func frameRateStatus(_ mode: AVistaFrameRateMode) -> Text {
        switch mode {
        case .fixed: return Text("撮影間隔を \(AVistaSpec.fps) fps に固定しました。")
        case .unsupported: return Text("現在の形式は \(AVistaSpec.fps) fps 非対応です。撮影間隔を固定せず、実測 fps を使います。")
        case .automatic: return Text("カメラが撮影間隔を自動調整するため、実測 fps を使います。")
        }
    }
    @ViewBuilder private var controls: some View {
        HStack(spacing: 12) {
            Group {
                switch lab.phase {
                case .off:
                    Button("今回だけ有効にする") { lab.enable() }
                case .setup:
                    Button("認識プロセスを開始") { lab.connect() }
                        .disabled(lab.executable == nil || lab.manifest == nil)
                case .ready, .result:
                    Button("プレビュー開始") { lab.preview(controller) }
                        .disabled(lab.requestingAccess)
                case .preview:
                    Button("録画開始") { lab.record(controller) }
                        .disabled(lab.requestingAccess)
                case .recording:
                    Button("録画を終了して認識") { lab.finish() }
                case .retained:
                    Button("再認識") { lab.retryRecognition() }
                case .failure:
                    Button("停止状態に戻す") { lab.stop() }
                default:
                    ProgressView().controlSize(.small)
                }
            }.buttonStyle(.borderedProminent)
            switch lab.phase {
            case .off, .failure, .stopping: EmptyView()
            case .retained:
                Button("録画を破棄", role: .destructive) { lab.discardTake() }
                Button("ラボを停止") { lab.stop() }
            case .setup, .ready, .result:
                Button("ラボを停止") { lab.stop() }
            default:
                Button("取り消して停止") { lab.stop(.cancelled) }.keyboardShortcut(.cancelAction)
            }
        }
    }
    private func output(_ result: AVistaResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            LabeledContent("処理時間（\(result.device.uppercased())）") {
                Text(String(format: "%.0f ms", result.timings_ms.total)).monospacedDigit()
            }
            LabeledContent("口元を確認できた割合") {
                Text(String(format: "%.1f %%", result.mouthPercent)).monospacedDigit()
            }
            if let clip = lab.clip {
                LabeledContent("実測 fps ／ 音声・映像の開始差") {
                    Text(String(format: "%.1f ／ %d ms・%d ms", clip.fps, clip.audioOffset, clip.videoOffset))
                        .monospacedDigit()
                }
            }
            if result.mouthPercent < 80 || !result.warnings.isEmpty {
                Text("口元の検出率または入力に注意が必要です。認識結果を確認してください。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: result.text.isEmpty ? "認識結果は空です。" : result.text)
                .privacySensitive().fixedSize(horizontal: false, vertical: true)
            Button("結果をコピー") { lab.copy() }.disabled(result.text.isEmpty)
        }
    }
}

private struct AVistaPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view.layer as? AVCaptureVideoPreviewLayer)?.session = nil
    }
}

/// AppWindows reuses one settings window. Its delegate must outlive the page's marker.
struct AVistaWindowObserver: NSViewRepresentable {
    @MainActor final class Monitor: NSObject, NSWindowDelegate {
        static let shared = Monitor(lab: .shared)
        private let lab: AVistaLab
        private let presentAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse
        private weak var observed: NSWindow?

        init(lab: AVistaLab,
             presentAlert: @escaping @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
            self.lab = lab
            self.presentAlert = presentAlert
        }

        func attach(to window: NSWindow) {
            guard observed !== window else { return }
            if observed?.delegate === self { observed?.delegate = nil }
            let nc = NotificationCenter.default
            nc.removeObserver(self)
            observed = window
            window.delegate = self
            for event in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification] {
                nc.addObserver(self, selector: #selector(end(_:)), name: event, object: window)
            }
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard !AVistaModal.isPresented else { return false }
            return lab.phase.allowsWindowClose {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "AVistaラボを停止して設定を閉じますか？"
                alert.informativeText = "進行中の録画や認識を中断します。今回の結果は失われます。"
                alert.addButton(withTitle: "キャンセル").keyEquivalent = "\u{1b}"
                alert.addButton(withTitle: "停止して閉じる")
                return AVistaModal.run { presentAlert(alert) } == .alertSecondButtonReturn
            }
        }

        // Only actual window events stop the lab, never a cancelled close request.
        @objc private func end(_ notification: Notification) { lab.stopIfActive() }
    }

    final class Marker: NSView {
        var monitor: Monitor?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            monitor?.attach(to: window)
        }
    }
    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        marker.monitor = .shared
        return marker
    }
    func updateNSView(_ view: Marker, context: Context) {}
}
#endif
