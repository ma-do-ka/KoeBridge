#if os(macOS)
import AVFoundation
import AppKit
import SwiftUI
import KoeBridgeCore

struct AVistaCameraSelection {
    private(set) var choices: [AVistaCamera] = []
    // Only explicit choices survive a refresh. A temporary fallback must not displace them.
    private var preferredID: String?

    var selected: AVistaCamera? {
        choices.first { $0.id == preferredID } ?? choices.first
    }

    mutating func refresh(_ cameras: [AVistaCamera]) {
        choices = cameras.sorted {
            if $0.isContinuity != $1.isContinuity { return !$0.isContinuity }
            return $0.id < $1.id
        }
    }

    mutating func select(_ id: String) {
        guard choices.contains(where: { $0.id == id }) else { return }
        preferredID = id
    }
}

struct AVistaCaptureEpoch {
    private(set) var active: UUID?
    mutating func begin() -> UUID { let id = UUID(); active = id; return id }
    mutating func invalidate() { active = nil }
    func allows(_ id: UUID) -> Bool { active == id }
}

enum AVistaInput: CaseIterable, Hashable {
    case camera, microphone

    var name: String { self == .camera ? "カメラ" : "マイク" }
    var mediaType: AVMediaType { self == .camera ? .video : .audio }
    var settingsURL: URL {
        let pane = self == .camera ? "Camera" : "Microphone"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!
    }
    var hasUsageDescription: Bool {
        let key = self == .camera ? "NSCameraUsageDescription" : "NSMicrophoneUsageDescription"
        let value = Bundle.main.object(forInfoDictionaryKey: key) as? String
        return value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    enum Permission: String {
        case undecided = "未決定", allowed = "許可", denied = "拒否"

        init(_ status: AVAuthorizationStatus) {
            switch status {
            case .notDetermined: self = .undecided
            case .authorized: self = .allowed
            case .restricted, .denied: self = .denied
            @unknown default: self = .denied
            }
        }
    }
    var permission: Permission { Permission(AVCaptureDevice.authorizationStatus(for: mediaType)) }
}

/// Only closed vocabularies and monotonic elapsed times cross the diagnostic boundary.
struct AVistaStageTrace {
    private(set) var stage: AVistaStage = .off
    private var started = ContinuousClock.now
    private let record: (String) -> Void

    init(record: @escaping (String) -> Void) { self.record = record }

    private func elapsed(until now: ContinuousClock.Instant) -> Int64 {
        let duration = started.duration(to: now).components
        return max(0, duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
    }

    mutating func enter(_ next: AVistaStage, now: ContinuousClock.Instant = .now) {
        guard stage != next else { return }
        if stage == .off {
            record("avista stage=\(next.rawValue)")
        } else {
            record("avista from=\(stage.rawValue) stage=\(next.rawValue) elapsed_ms=\(elapsed(until: now))")
        }
        stage = next
        started = now
    }

    func failed(_ fault: AVistaFault, now: ContinuousClock.Instant = .now) -> AVistaFault {
        record("avista stage=\(stage.rawValue) fault=\(fault.kind.rawValue) elapsed_ms=\(elapsed(until: now))")
        return fault.at(stage)
    }
}

struct AVistaSession {
    enum Phase: Equatable {
        case off, setup, connecting, ready, authorizing(AVistaInput), preview, startingRecording, recording, finishing, recognizing
        case result, stopping, failure(AVistaFault, preceding: AVistaFault? = nil)
        case retained(AVistaFault)
        func allowsWindowClose(confirmStop: () -> Bool) -> Bool {
            switch self {
            case .startingRecording, .recording, .finishing, .recognizing: return confirmStop()
            default: return true
            }
        }
        var label: String {
            switch self {
            case .off: return "オフ"
            case .setup: return "未接続"
            case .connecting: return "接続を確認中"
            case .ready: return "接続済み・カメラ停止中"
            case .authorizing: return "機器と許可を確認中"
            case .preview: return "プレビュー中・録画していません"
            case .startingRecording: return "録画を開始中"
            case .recording: return "録画中・最長60秒"
            case .finishing: return "収録を終了中"
            case .recognizing: return "このMacで認識中"
            case let .retained(error):
                if error.kind == .timeout { return "認識が制限時間を超えました。保持した録画で再認識できます。" }
                if error.kind == .teardown || error.kind == .cleanup {
                    return "停止または削除を確認できません。録画を保持しています。ラボの停止を再試行してください。"
                }
                return "認識できませんでした（\(error.recognitionCode)）。録画を保持しています。"
            case .result: return "認識結果・一時ファイル削除済み"
            case .stopping: return "停止・一時ファイル削除中"
            case let .failure(error, preceding):
                return [preceding?.message, error.message].compactMap { $0 }.joined(separator: "\n")
            }
        }
    }
    private(set) var phase = Phase.off
    private(set) var token = UUID()
    private var connectionStarted: ContinuousClock.Instant?
    mutating func enter(_ new: Phase, at now: ContinuousClock.Instant = .now) -> UUID {
        token = UUID()
        phase = new
        connectionStarted = new == .connecting ? now : nil
        return token
    }
    func statusLabel(at now: ContinuousClock.Instant = .now) -> String {
        guard let connectionStarted else { return phase.label }
        let seconds = max(0, connectionStarted.duration(to: now).components.seconds)
        return "\(phase.label)（\(seconds)秒）"
    }
    func current(_ id: UUID) -> Bool { token == id }
    static func authorize(camera: Bool, hasInfo: Bool, granted: Bool) throws {
        if !hasInfo { throw camera ? AVistaFault.cameraKey : AVistaFault.micKey }
        if !granted { throw camera ? AVistaFault.deniedCamera : AVistaFault.deniedMic }
    }
    static func canRecord(_ phase: Phase, unlocked: Bool, busy: Bool) -> Bool {
        phase == .preview && unlocked && !busy
    }
}

/// Only picker choices survive a session. A stored path never grants permission to launch.
struct AVistaSelection {
    let executable: URL?
    let manifest: URL?
    let isDefault: Bool

    private static let executableKey = "avista.manualExecutablePath"
    private static let manifestKey = "avista.manualManifestPath"

    static func remember(_ url: URL, binary: Bool, in defaults: UserDefaults) {
        defaults.set(url.path, forKey: binary ? executableKey : manifestKey)
    }

    static func restore(from defaults: UserDefaults,
                        discover: () -> (executable: URL, manifest: URL)?) -> Self {
        func checked(_ key: String, binary: Bool) -> URL? {
            guard let path = defaults.string(forKey: key), path.hasPrefix("/"),
                  !path.utf8.contains(0) else { return nil }
            // Keep the picker path. As in AVistaProcess.start, never turn a leaf
            // symlink into a trusted regular file by canonicalizing it first.
            let manager = FileManager.default
            guard let attributes = try? manager.attributesOfItem(atPath: path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  binary ? manager.isExecutableFile(atPath: path) : manager.isReadableFile(atPath: path)
            else { return nil }
            return URL(fileURLWithPath: path, isDirectory: false)
        }
        return resolve(executable: checked(executableKey, binary: true),
                       manifest: checked(manifestKey, binary: false), discover: discover)
    }

    static func resolve(executable: URL?, manifest: URL?,
                        discover: () -> (executable: URL, manifest: URL)?) -> Self {
        let fallback = executable == nil || manifest == nil ? discover() : nil
        return Self(executable: executable ?? fallback?.executable,
                    manifest: manifest ?? fallback?.manifest,
                    isDefault: executable == nil && manifest == nil && fallback != nil)
    }
}

/// Observe the actual key even while the lab page (and its SwiftUI subscriptions) is gone.
private final class AVistaRelockObserver: NSObject {
    private let defaults: UserDefaults
    private let onRelock: @MainActor @Sendable () -> Void

    init(defaults: UserDefaults, onRelock: @escaping @MainActor @Sendable () -> Void) {
        self.defaults = defaults
        self.onRelock = onRelock
        super.init()
        defaults.addObserver(self, forKeyPath: DeveloperToolsUnlockStore.defaultsKey,
                             options: [.new], context: nil)
    }
    deinit { defaults.removeObserver(self, forKeyPath: DeveloperToolsUnlockStore.defaultsKey) }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard change?[.newKey] as? Bool != true else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { onRelock() }
        } else {
            DispatchQueue.main.async(execute: onRelock)
        }
    }
}

/// AppKit's modal loop still delivers settings requests. The lab phase can
/// change during that loop, so track the presentation itself, including nesting.
@MainActor
enum AVistaModal {
    private(set) static var isPresented = false

    @discardableResult
    static func run(_ present: () -> NSApplication.ModalResponse) -> NSApplication.ModalResponse {
        let previous = isPresented
        isPresented = true
        defer { isPresented = previous }
        return present()
    }
}

@MainActor
final class AVistaLab: ObservableObject {
    @Published private(set) var state = AVistaSession()
    @Published private(set) var executable: URL?
    @Published private(set) var manifest: URL?
    @Published private(set) var hello: AVistaHello?
    @Published private(set) var didRecognize = false
    @Published private(set) var result: AVistaResult?
    @Published private(set) var clip: AVistaClip?
    @Published private(set) var cameras = AVistaCameraSelection()
    @Published private(set) var frameRateMode: AVistaFrameRateMode?
    @Published private(set) var session: AVCaptureSession?
    @Published private var selectedDevice = "auto"
    var device: String { child?.launchDevice ?? selectedDevice }
    @Published private(set) var checkedDevices: AVistaHello.Devices?
    @Published private(set) var sidecarIsDefault = false
    @Published var measurementMode = false
    @Published private(set) var measurementFailed = false
    private var pendingMeasurement: AVistaTakeMetadata?
    private var closingChild: Task<Void, Error>?
    private var child: AVistaProcess?
    private var files: AVistaFiles?
    private var capture: AVistaCapture?
    private weak var lease: VoiceController?
    static let shared = AVistaLab(sidecarRoot: defaultSidecarRoot, temporaryDirectory: FileManager.default.temporaryDirectory,
                                  unlocked: { DeveloperToolsUnlockStore.isUnlocked() },
                                  measurementFolder: AVistaMeasurement.folder,
                                  record: { DiagnosticLog.record($0) })
    private let defaults: UserDefaults
    private let sidecarRoot: URL
    private let temporaryDirectory: URL
    private let unlocked: () -> Bool
    private let measurementFolder: () throws -> URL
    private let operations: CaptureOperations
    private var relockObserver: AVistaRelockObserver?
    private var trace: AVistaStageTrace
    @Published private(set) var permissions: [AVistaInput: AVistaInput.Permission] = [:]
    @Published private(set) var requestingAccess = false
    @Published private(set) var settingsUnavailable: AVistaInput?

    struct CaptureOperations {
        var authorize: @MainActor (AVMediaType) async throws -> Void = { try await AVistaLab.permission($0) }
        var preview: @MainActor (AVistaCapture) async throws -> Void = { try await $0.preview() }
        var record: @MainActor (AVistaCapture) async throws -> Void = { try await $0.record() }
    }

    init(defaults: UserDefaults = .standard, sidecarRoot: URL, temporaryDirectory: URL,
         unlocked: @escaping () -> Bool,
         measurementFolder: @escaping () throws -> URL = AVistaMeasurement.folder,
         record: @escaping (String) -> Void,
         operations: CaptureOperations = CaptureOperations()) {
        self.defaults = defaults
        self.sidecarRoot = sidecarRoot
        self.temporaryDirectory = temporaryDirectory
        self.unlocked = unlocked
        self.measurementFolder = measurementFolder
        self.operations = operations
        trace = AVistaStageTrace(record: record)
        relockObserver = AVistaRelockObserver(defaults: defaults) { [weak self] in
            self?.stopIfActive()
        }
    }

    convenience init(defaults: UserDefaults = .standard, sidecarRoot: URL? = nil,
                     temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                     operations: CaptureOperations = CaptureOperations()) {
        self.init(defaults: defaults,
                  sidecarRoot: sidecarRoot ?? Self.defaultSidecarRoot,
                  temporaryDirectory: temporaryDirectory,
                  unlocked: { DeveloperToolsUnlockStore.isUnlocked(defaults: defaults) },
                  measurementFolder: AVistaMeasurement.folder,
                  record: { DiagnosticLog.record($0) },
                  operations: operations)
    }

    convenience init(sidecarRoot: URL, temporaryDirectory: URL,
                     unlocked: @escaping () -> Bool,
                     measurementFolder: @escaping () throws -> URL) {
        self.init(defaults: .standard,
                  sidecarRoot: sidecarRoot,
                  temporaryDirectory: temporaryDirectory,
                  unlocked: unlocked,
                  measurementFolder: measurementFolder,
                  record: { DiagnosticLog.record($0) },
                  operations: CaptureOperations())
    }

    private enum AfterProbe {
        case choose(AVistaHello.Devices)
        case connectMPS
    }
    private var afterProbe: AfterProbe?
    private var captureEpoch = AVistaCaptureEpoch()
    private var quitReply: ((Bool) -> Void)?
    // One settings lab may own devices/processes. Nothing registered when the lab is off.
    private static weak var activeLab: AVistaLab?
    static func deferApplicationTermination(_ reply: @escaping (Bool) -> Void) -> Bool {
        guard let lab = activeLab else { return false }
        if lab.quitReply == nil {
            lab.quitReply = reply
            lab.stop()
        }
        return true
    }
    private var live: Bool { unlocked() && quitReply == nil }
    var phase: AVistaSession.Phase { state.phase }
    var configurable: Bool { phase == .setup && child == nil && files == nil }
    @discardableResult
    private func set(_ phase: AVistaSession.Phase) -> UUID {
        switch phase {
        case .off: trace.enter(.off)
        case .setup: trace.enter(.setup)
        case .connecting: trace.enter(.connect)
        case .ready: trace.enter(.ready)
        case .authorizing(.camera): trace.enter(.previewSetup)
        case .authorizing(.microphone): trace.enter(.recordSetup)
        case .preview: trace.enter(.preview)
        case .startingRecording: trace.enter(.recordSetup)
        case .recording: trace.enter(.record)
        case .finishing: trace.enter(.finish)
        case .recognizing: trace.enter(.transcribe)
        case .retained: trace.enter(.transcribe)
        case .result: trace.enter(.result)
        case .stopping: trace.enter(.stop)
        case .failure: trace.enter(.failure)
        }
        return state.enter(phase)
    }

    func sweep() {
        guard phase == .off else { return }
        let start = ContinuousClock.now
        do { try AVistaFiles.sweep(in: temporaryDirectory) } catch {
            trace.enter(.cleanup, now: start)
            set(.failure(trace.failed(.cleanup)))
        }
    }
    static var defaultSidecarRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KoeBridge", isDirectory: true)
            .appendingPathComponent("AVista", isDirectory: true)
    }
    /// The fixed layout is `<root>/sidecar/avista_v1` plus `<root>/sidecar/MODEL_MANIFEST.json`.
    /// Returns the pair only when both resolve to regular files and the entry is executable.
    static func discoverDefaultSidecar(in root: URL,
                                       fileManager: FileManager = .default) -> (executable: URL, manifest: URL)? {
        let sidecar = root.appendingPathComponent("sidecar", isDirectory: true)
        let executable = sidecar.appendingPathComponent("avista_v1").resolvingSymlinksInPath()
        let manifest = sidecar.appendingPathComponent("MODEL_MANIFEST.json").resolvingSymlinksInPath()
        func isRegularFile(_ url: URL) -> Bool {
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                  let type = attributes[.type] as? FileAttributeType else { return false }
            return type == .typeRegular
        }
        guard isRegularFile(executable), isRegularFile(manifest),
              fileManager.isExecutableFile(atPath: executable.path) else { return nil }
        return (executable, manifest)
    }
    func enable() {
        guard live, phase == .off else { return }
        set(.setup)
        let selection = AVistaSelection.restore(from: defaults) {
            Self.discoverDefaultSidecar(in: sidecarRoot)
        }
        executable = selection.executable
        manifest = selection.manifest
        sidecarIsDefault = selection.isDefault
    }
    var canSelectCamera: Bool { phase == .setup || phase == .ready || phase == .result }
    var activeCameraName: String? { session == nil ? nil : cameras.selected?.name }
    func refreshCameras() {
        guard live, canSelectCamera else { return }
        cameras.refresh(AVistaCamera.discover())
    }
    func selectCamera(_ id: String) {
        guard live, canSelectCamera else { return }
        cameras.select(id)
    }
    func pick(binary: Bool) {
        guard live, configurable else { return }
        let panel = NSOpenPanel()
        panel.title = binary ? "信頼できるローカルの実行ファイルを選択" : "モデルのmanifestを選択"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard AVistaModal.run({ panel.runModal() }) == .OK, let url = panel.url else { return }
        select(url, binary: binary)
    }
    func select(_ url: URL, binary: Bool) {
        guard live, configurable else { return }
        AVistaSelection.remember(url, binary: binary, in: defaults)
        if binary { executable = url } else { manifest = url }
        sidecarIsDefault = false
        checkedDevices = nil
        selectedDevice = "auto"
    }
    func selectDevice(_ choice: String) {
        guard live, configurable, checkedDevices?.choices.contains(choice) == true else { return }
        selectedDevice = choice
    }
    func connect(checkDevicesOnly: Bool = false) {
        guard live, configurable, let executable, let manifest else { return }
        let requested = checkDevicesOnly ? "auto" : device
        guard Self.activeLab == nil || Self.activeLab === self else { return }
        Self.activeLab = self
        let token = set(.connecting)
        Task {
            guard state.current(token) else { return }
            guard live else { stop(.cancelled); return }
            do {
                let space = try AVistaFiles(base: temporaryDirectory)
                files = space
                let runner = newChild(in: space, device: requested)
                let h = try await runner.start(executable: executable, manifest: manifest)
                guard state.current(token) else { return }
                if checkDevicesOnly {
                    stop(afterProbe: .choose(h.devices))
                    return
                }
                // The engine maps auto to CPU. An MPS-only hello needs a fresh process
                // because the fallback environment is fixed at launch.
                if requested == "auto", !h.devices.cpu, h.devices.mps {
                    stop(afterProbe: .connectMPS)
                    return
                }
                // Revalidate explicit selections, including the MPS relaunch.
                guard h.devices.accepts(requested) else { throw AVistaFault.remote("device_unavailable") }
                hello = h
                set(.ready)
            } catch { fail(error, token: token) }
        }
    }
    private func newChild(in files: AVistaFiles, device: String) -> AVistaProcess {
        let runner = AVistaProcess(root: files.dir, device: device)
        child = runner
        runner.onExit = { [weak self, weak runner] in
            guard let self, let runner, self.child === runner else { return }
            // A timeout reply can be immediately followed by exit 124.
            // The recognition task owns this transition, including the retained take.
            switch self.phase {
            case .recognizing, .retained, .stopping: return
            default: self.stop(.processDied)
            }
        }
        return runner
    }

    private static func permission(_ kind: AVMediaType) async throws {
        let camera = kind == .video
        let key = camera ? "NSCameraUsageDescription" : "NSMicrophoneUsageDescription"
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw camera ? AVistaFault.cameraKey : AVistaFault.deniedMic
        }
        let current = AVCaptureDevice.authorizationStatus(for: kind)
        var granted = current == .authorized
        if current == .notDetermined { granted = await AVCaptureDevice.requestAccess(for: kind) }
        try AVistaSession.authorize(camera: camera, hasInfo: true, granted: granted)
    }

    func refreshPermissions() {
        permissions = Dictionary(uniqueKeysWithValues: AVistaInput.allCases.map { ($0, $0.permission) })
        if let input = settingsUnavailable, permissions[input] != .denied { settingsUnavailable = nil }
    }

    func openSettings(_ input: AVistaInput) {
        guard live else { return }
        refreshPermissions()
        guard permissions[input] == .denied else { return }
        settingsUnavailable = NSWorkspace.shared.open(input.settingsURL) ? nil : input
    }

    // This action does not start a session or advance the capture state.
    func requestPermission(_ input: AVistaInput) async {
        guard live, !requestingAccess else { return }
        defer { refreshPermissions() }
        guard input.hasUsageDescription, input.permission == .undecided else { return }
        requestingAccess = true
        defer { requestingAccess = false }
        _ = await AVCaptureDevice.requestAccess(for: input.mediaType)
    }

    private func permission(_ input: AVistaInput) async throws {
        await requestPermission(input)
        try AVistaSession.authorize(camera: input == .camera, hasInfo: input.hasUsageDescription,
                                    granted: input.permission == .allowed)
    }
    func preview(_ controller: VoiceController) {
        guard live, !requestingAccess, phase == .ready || phase == .result, let files else { return }
        let token = set(.authorizing(.camera))
        guard controller.canStartBenchRecording, !controller.benchRecordingActive else { stop(.busy); return }
        frameRateMode = nil
        result = nil
        clip = nil
        measurementFailed = false
        Task {
            guard state.current(token), live else { return }
            do {
                try await operations.authorize(.video)
                guard state.current(token), live else { return }
                // Discovery may have returned no devices before camera permission was granted.
                if cameras.selected == nil { cameras.refresh(AVistaCamera.discover()) }
                guard let selected = cameras.selected else { throw AVistaFault.noCamera }
                let epoch = captureEpoch.begin()
                let camera = AVistaCapture(files: files, cameraID: selected.id, fault: { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.captureEpoch.allows(epoch) else { return }
                        self.stop(error)
                    }
                }, autoEnd: { [weak self] in
                    Task { @MainActor in
                        guard let self, self.captureEpoch.allows(epoch) else { return }
                        self.finish()
                    }
                })
                capture = camera
                trace.enter(.preview)
                try await operations.preview(camera)
                guard state.current(token), live else { return }
                session = camera.session
                set(.preview)
            } catch { fail(error, token: token) }
        }
    }
    func record(_ controller: VoiceController) {
        guard let capture, phase == .preview, !requestingAccess else { return }
        guard AVistaSession.canRecord(phase, unlocked: live,
                                      busy: !controller.canStartBenchRecording || controller.benchRecordingActive)
        else { stop(.busy); return }
        // Capture can already be writing before the main actor resumes from record().
        let token = state.enter(.startingRecording)
        Task {
            guard state.current(token), live else { return }
            do {
                try await operations.authorize(.audio)
                guard state.current(token), live else { return }
                guard controller.beginBenchRecordingSession(onInterrupt: { [weak self] in self?.stop(.cancelled) })
                else { throw AVistaFault.busy }
                lease = controller
                trace.enter(.record)
                try await operations.record(capture)
                guard state.current(token), live else { return }
                if let mode = capture.frameRateMode {
                    frameRateMode = mode
                    DiagnosticLog.record(mode.diagnostic)
                }
                set(.recording)
            } catch { fail(error, token: token) }
        }
    }
    private func releaseLease() {
        lease?.endBenchRecordingSession()
        lease = nil
    }
    func finish() {
        guard phase == .recording, let capture else { return }
        finishTake { _ in try await capture.finish() }
    }

    // The capture boundary supplies a finalized WAV / MP4 pair in the leased directory.
    func finishTake(_ finalize: @escaping (AVistaFiles) async throws -> AVistaClip) {
        guard live, let files, child != nil, hello != nil, phase == .recording || phase == .ready else { return }
        session = nil
        let token = set(.finishing)
        Task {
            guard currentTake(token) else { return }
            do {
                let info = try await finalize(files)
                guard currentTake(token) else { return }
                captureEpoch.invalidate()
                capture = nil
                releaseLease()
                clip = info
                recognize(info, in: files, firstAttempt: true)
            } catch { fail(error, token: token) }
        }
    }

    private func currentTake(_ token: UUID) -> Bool {
        guard state.current(token) else { return false }
        guard live, !Task.isCancelled else { stop(.cancelled); return false }
        return true
    }

    func retryRecognition() {
        guard live, case .retained = phase, let clip, let files else { return }
        recognize(clip, in: files, firstAttempt: false)
    }

    func discardTake() {
        guard case .retained = phase, let files else { return }
        guard live, child?.isRunning == true, hello != nil else { stop(); return }
        do { try files.clear() } catch { stop(.cleanup); return }
        clip = nil
        pendingMeasurement = nil
        measurementFailed = false
        set(.ready)
    }

    private func recognize(_ info: AVistaClip, in files: AVistaFiles, firstAttempt: Bool) {
        trace.enter(.transcribe)
        let token = state.enter(.recognizing)
        Task {
            let takeDevice = device
            guard currentTake(token) else { return }
            let outcome: Result<AVistaResult, AVistaFault>
            do {
                try files.validate()
                if child?.isRunning != true || hello == nil {
                    // A dead peer or an incomplete exchange cannot serve another request.
                    // Keep the lease and the same paths through a fresh handshake.
                    try await closeChild()
                    guard currentTake(token) else { return }
                    try files.removeStoppedPID()
                    guard let executable, let manifest else { throw AVistaFault.badFile }
                    let runner = newChild(in: files, device: takeDevice)
                    let h = try await runner.start(executable: executable, manifest: manifest)
                    guard currentTake(token) else { return }
                    hello = h
                }
                guard let child, let hello else { throw AVistaFault.processDied }
                outcome = .success(try await child.transcribe(info, hello: hello, device: device))
            } catch {
                outcome = .failure(error as? AVistaFault ?? .malformed)
            }
            guard currentTake(token) else { return }
            measure(outcome, clip: info, files: files, firstAttempt: firstAttempt)
            switch outcome {
            case .success(let answer):
                trace.enter(.cleanup)
                do { try files.clear() } catch { stop(.cleanup); return }
                pendingMeasurement = nil
                result = answer
                didRecognize = true
                set(.result)
            case .failure(let fault):
                // Only a complete error response leaves a reusable protocol stream.
                if fault.kind == .remote, child?.isRunning == true, hello != nil {
                    set(.retained(fault))
                    return
                }
                do { try await closeChild() }
                catch {
                    guard currentTake(token) else { return }
                    set(.retained(error as? AVistaFault ?? .teardown))
                    return
                }
                guard currentTake(token) else { return }
                set(.retained(fault))
            }
        }
    }

    // One measurement per recording. Retrying must neither inflate the denominator
    // nor turn a first-pass failure into a measured success.
    private func measure(_ outcome: Result<AVistaResult, AVistaFault>, clip: AVistaClip,
                         files: AVistaFiles, firstAttempt: Bool) {
        guard measurementMode else { return }
        trace.enter(.measurement)
        if firstAttempt {
            let timestamp = Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
            pendingMeasurement = .make(takeID: UUID(), clip: clip, outcome: outcome, exportedAt: timestamp)
        }
        guard let pendingMeasurement else { return }
        do {
            try files.validate()
            try AVistaMeasurement.export(audio: files.audio, metadata: pendingMeasurement, folder: try measurementFolder())
            self.pendingMeasurement = nil
            measurementFailed = false
        } catch {
            measurementFailed = true
        }
    }

    // Window close / quit may arrive while a failed exchange is being retired.
    // Join that exact stop before permitting either deletion or a new PID.
    private func closeChild() async throws {
        guard let child else { return }
        hello = nil
        let task = closingChild ?? Task { try await child.stop() }
        closingChild = task
        let result = await task.result
        if self.child === child { closingChild = nil }
        try result.get()
        if self.child === child { self.child = nil }
    }

    private func fail(_ error: Error, token: UUID) {
        guard state.current(token) else { return }
        if let fault = error as? AVistaFault { stop(fault); return }
        if error is CancellationError { stop(.cancelled); return }
        switch trace.stage {
        case .connect, .transcribe: stop(.malformed)
        case .measurement: stop(.measurement)
        case .cleanup: stop(.cleanup)
        default: stop(.capture)
        }
    }
    func copy() {
        guard live, phase == .result, let result, !result.text.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(result.text, forType: .string)
    }
    func stopIfActive() {
        guard phase != .off else { return }
        stop()
    }
    func appeared() {
        refreshPermissions()
        sweep()
    }
    func stop(_ reason: AVistaFault? = nil) {
        stop(reason, afterProbe: nil)
    }
    private func stop(_ reason: AVistaFault? = nil, afterProbe action: AfterProbe?) {
        // A second stop (window close, relock, quit) cancels setup or relaunch.
        afterProbe = action
        guard phase != .stopping else { return }
        checkedDevices = nil
        let failure = reason.map { trace.failed($0) }
        set(.stopping)
        captureEpoch.invalidate()
        pendingMeasurement = nil
        measurementFailed = false
        session = nil
        frameRateMode = nil
        cameras.refresh([])
        hello = nil
        result = nil
        didRecognize = false
        clip = nil
        selectedDevice = "auto"
        Task {
            if let capture {
                guard await capture.cancel() else { finishStop(failure, stopFault: .teardown); return }
                self.capture = nil
            }
            releaseLease()
            do { try await closeChild() }
            catch { finishStop(failure, stopFault: error as? AVistaFault ?? .processDied); return }
            do {
                trace.enter(.cleanup)
                try files?.dispose()
                files = nil
                try AVistaFiles.sweep(in: temporaryDirectory)
            } catch { finishStop(failure, stopFault: .cleanup); return }
            finishStop(failure, stopFault: nil)
        }
    }
    static func unconfirmedStopAlert(_ fault: AVistaFault) -> (title: String, message: String) {
        ("停止を確認できません",
         "\(fault.message)\nAVistaラボページで「停止状態に戻す」を選んで再試行してください。")
    }
    private func presentUnconfirmedStopAlert(_ fault: AVistaFault) {
        let text = Self.unconfirmedStopAlert(fault)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.message
        AVistaModal.run { alert.runModal() }
    }
    private func finishStop(_ reason: AVistaFault?, stopFault: AVistaFault?) {
        let confirmed = stopFault == nil
        if confirmed, Self.activeLab === self { Self.activeLab = nil }
        if let stopFault {
            set(.failure(trace.failed(stopFault), preceding: reason))
        } else if let reason {
            set(.failure(reason))
        } else { set(.off) }
        let reply = quitReply
        quitReply = nil
        let action = afterProbe
        afterProbe = nil
        if confirmed, phase == .off, reply == nil, let action, live {
            switch action {
            case .choose(let devices):
                checkedDevices = devices
                selectedDevice = devices.choices.first ?? "auto"
                set(.setup)
            case .connectMPS:
                selectedDevice = "mps"
                set(.setup)
                connect()
            }
        } else {
            executable = nil
            manifest = nil
            sidecarIsDefault = false
        }
        reply?(confirmed) // AppKit's normal quit waits for confirmed teardown and unlink.
        if let stopFault, stopFault.kind == .cleanup || stopFault.kind == .teardown {
            presentUnconfirmedStopAlert(stopFault)
        }
    }
}
#endif
