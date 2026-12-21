#if os(macOS)
import Foundation

/// All AV capture and protocol assumptions live here. No automatic discovery.
enum AVistaSpec {
    static let fps = 25, width = 640, height = 360, hz = 16_000
    static let captureWidth = 1280, captureHeight = 720
    static let videoName = "video.mp4"
    static let maxMS = 60_000, deadlineMS = 120_000, helloMS = 30_000, graceMS = 5_000
    static let limit = 65_536, audioLimit = 10 << 20, videoLimit = 256 << 20
    static let audioFormat = "wav_pcm_s16le_16000_mono"
    static let model = "enactic/avista-base"
    static let revision = "8b724307cbd07702ece89db6d046f9f9f617e784"
    static let weights = "35ee1a95844cd8f2f45822d0c8c5f167727337bc5a616e95a02b4b0a4341ca2b"
    static let hostToleranceMS = 120
    static let offline = ["HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1",
                          "HF_DATASETS_OFFLINE": "1", "PYTHONDONTWRITEBYTECODE": "1",
                          "PYTHONUNBUFFERED": "1", "PYTHONNOUSERSITE": "1", "LANG": "en_US.UTF-8"]
    static func environment(device: String) -> [String: String] {
        var environment = offline
        if device == "mps" { environment["AVISTA_MPS_FALLBACK"] = "1" }
        return environment
    }

    static func args(root: URL, manifest: URL) -> [String] {
        ["serve", "--protocol", "1", "--allowed-root", root.path, "--model-manifest", manifest.path]
    }
}

enum AVistaStage: String, CaseIterable {
    case off, setup, connect, ready, previewSetup, preview, recordSetup, record, finish, transcribe
    case measurement, cleanup, result, stop, failure

    var label: String {
        switch self {
        case .off: return "ラボ停止中"
        case .setup: return "接続準備"
        case .connect: return "接続確認（hello）"
        case .ready: return "接続済み・待機中"
        case .previewSetup: return "プレビュー準備"
        case .preview: return "プレビュー"
        case .recordSetup: return "録画準備"
        case .record: return "録画"
        case .finish: return "録画終了処理"
        case .transcribe: return "認識"
        case .measurement: return "測定データの保存"
        case .cleanup: return "一時ファイルの削除"
        case .result: return "結果表示中"
        case .stop: return "停止処理"
        case .failure: return "エラー表示中"
        }
    }
}

struct AVistaFault: Error, Equatable {
    enum Kind: String, CaseIterable {
        case deniedCamera, deniedMic, cameraKey, micKey, noCamera, noMic, busy, detached, disk, cleanup, measurement
        case badFile, processDied, malformed, oversized, timeout, cancelled, capture, sync, cadence, teardown, remote
    }
    let kind: Kind
    let stage: AVistaStage
    private let remoteCode: String?

    init(_ kind: Kind, at stage: AVistaStage, code: String? = nil) {
        self.kind = kind
        self.stage = stage
        remoteCode = kind == .remote ? code.flatMap { AVistaWire.codes.contains($0) ? $0 : nil } : nil
    }

    // Leaf operations supply their native context. Shared helpers are rebound by the calling operation.
    func at(_ stage: AVistaStage) -> Self { Self(kind, at: stage, code: remoteCode) }
    var wireCode: String? { remoteCode }
    static let deniedCamera = Self(.deniedCamera, at: .preview)
    static let deniedMic = Self(.deniedMic, at: .record)
    static let cameraKey = Self(.cameraKey, at: .preview)
    static let micKey = Self(.micKey, at: .record)
    static let noCamera = Self(.noCamera, at: .preview)
    static let noMic = Self(.noMic, at: .record)
    static let busy = Self(.busy, at: .record)
    static let detached = Self(.detached, at: .record)
    static let disk = Self(.disk, at: .record)
    static let cleanup = Self(.cleanup, at: .cleanup)
    static let measurement = Self(.measurement, at: .measurement)
    static let badFile = Self(.badFile, at: .connect)
    static let processDied = Self(.processDied, at: .connect)
    static let malformed = Self(.malformed, at: .connect)
    static let oversized = Self(.oversized, at: .connect)
    static let timeout = Self(.timeout, at: .finish)
    static let cancelled = Self(.cancelled, at: .record)
    static let capture = Self(.capture, at: .record)
    static let sync = Self(.sync, at: .finish)
    static let cadence = Self(.cadence, at: .record)
    static let teardown = Self(.teardown, at: .stop)
    static func remote(_ code: String) -> Self { Self(.remote, at: .connect, code: code) }

    var message: String { "【\(stage.label)】\(detail)" }

    private var detail: String {
        switch kind {
        case .cameraKey: return "カメラ利用説明がありません。対応する検証版が必要です。"
        case .micKey: return "マイク利用説明がありません。対応する検証版が必要です。"
        case .deniedCamera: return "カメラの許可状態を確認してください。"
        case .deniedMic: return "マイクの許可状態を確認してください。"
        case .noCamera: return "対応カメラを接続してください。"
        case .noMic: return "マイクを接続してください。"
        case .busy: return "録音や更新が終わってから再試行してください。"
        case .detached: return "機器の接続を確認してから再試行してください。"
        case .disk: return "空き容量や一時領域の書き込み権限を確認してください。"
        case .measurement: return "書き出しを確認できません。空き容量や測定フォルダの権限を確認してください。"
        case .cleanup:
            if stage == .connect { return "一時領域を準備できません。書き込み権限を確認してください。" }
            return "一時ファイルの削除を確認できません。再試行まで停止します。"
        case .badFile:
            return stage == .connect ? "実行ファイルとモデルの設定ファイルを確認してください。" : "収録ファイルを確認できません。"
        case .processDied:
            if stage == .stop { return "認識プロセスの終了を確認できません。もう一度停止してください。" }
            return "認識プロセスが停止したか、通信できません。実行ファイルを確認してください。"
        case .malformed: return "応答が仕様に一致しません。protocol 1 の版を選んでください。"
        case .oversized: return "通信データが64 KiBを超えました。認識プログラムの版を確認してください。"
        case .timeout:
            switch stage {
            case .connect: return "応答が制限時間内に届きませんでした。停止後に再接続してください。"
            case .previewSetup, .preview: return "制限時間を超えました。カメラの接続と許可を確認してください。"
            case .recordSetup, .record: return "制限時間を超えました。カメラとマイクを確認してください。"
            case .finish: return "制限時間内に録画を確定できませんでした。空き容量と機器を確認してください。"
            case .transcribe: return "制限時間を超えました。停止後に短く録り直してください。"
            case .stop, .cleanup: return "制限時間を超えました。もう一度停止してください。"
            default: return "制限時間を超えました。再試行してください。"
            }
        case .cancelled: return "取り消しました。"
        case .capture:
            return stage == .preview ? "映像を表示できません。カメラを確認してください。" : "収録できません。機器の形式を確認してください。"
        case .sync: return "音声と映像がずれています。機器の接続を確認してください。"
        case .cadence: return "映像のコマが抜けたか撮影間隔が不安定でした。カメラの設定を確認してください。"
        case .teardown: return "停止を確認できません。終了や再開の前に、もう一度停止してください。"
        case .remote:
            let code = remoteCode ?? "unknown"
            return stage == .connect
                ? "接続できません（\(code)）。認識プログラムとモデルの設定を確認してください。"
                : "処理できません（\(code)）。モデルと入力条件を確認してください。"
        }
    }
}

/// Detect an incomplete or variable-rate take without inventing/resampling frames.
struct AVistaCadence {
    private(set) var timestamps: [Double] = []
    mutating func append(_ seconds: Double) throws {
        guard seconds.isFinite, timestamps.count < 3_600,
              timestamps.last.map({ seconds > $0 }) ?? true else { throw AVistaFault.cadence }
        timestamps.append(seconds)
    }
    func checkedFrameRate() throws -> Double {
        guard timestamps.count >= 2, let first = timestamps.first, let last = timestamps.last else {
            throw AVistaFault.cadence
        }
        let intervals = zip(timestamps, timestamps.dropFirst()).map { $1 - $0 }.sorted()
        let middle = intervals.count / 2
        let median = intervals.count.isMultiple(of: 2) ?
            (intervals[middle - 1] + intervals[middle]) / 2 : intervals[middle]
        let rate = Double(timestamps.count - 1) / (last - first)
        guard rate.isFinite && (1...60).contains(rate),
              median.isFinite, median > 0,
              intervals.allSatisfy({
                  $0 >= median / 2 - 1e-9 && $0 <= median * 1.5 + 1e-9
              }),
              timestamps.enumerated().allSatisfy({ i, t in
                  abs((t - first) - Double(i) / rate) <= 0.012 + 1e-9
              }) else { throw AVistaFault.cadence }
        return rate
    }
    func validateAudioOverlap(milliseconds: Double, offsetMS: Int, rate: Double) throws {
        guard milliseconds.isFinite, abs(offsetMS) <= AVistaSpec.hostToleranceMS,
              rate.isFinite && (1...60).contains(rate) else { throw AVistaFault.sync }
        let videoCut = (Double(max(-offsetMS, 0)) * rate / 1000).rounded(.toNearestOrEven)
        let audioSpan = milliseconds - Double(max(offsetMS, 0))
        let videoSpan = (Double(timestamps.count) - videoCut) * 1000 / rate
        guard audioSpan > 0, videoSpan > 0, abs(audioSpan - videoSpan) <= 120 + 1e-9 else {
            throw AVistaFault.sync
        }
    }
}

struct AVistaClip {
    let duration: Int, audioOffset: Int, videoOffset: Int, fps: Double
    // Protocol 1 rejects anything above 120 s. Reserve 60 s for cold load
    // (observed up to 30.4 s), then one millisecond per millisecond of media.
    var deadlineMS: Int {
        let base = 60_000
        return base + min(max(0, duration), AVistaSpec.deadlineMS - base)
    }

    func validate() throws {
        guard (1...AVistaSpec.maxMS).contains(duration), fps.isFinite, fps >= 1, fps <= 60,
              (0...AVistaSpec.maxMS).contains(audioOffset), (0...AVistaSpec.maxMS).contains(videoOffset),
              abs(videoOffset - audioOffset) <= AVistaSpec.hostToleranceMS else { throw AVistaFault.sync }
    }
}

struct AVistaLine {
    private(set) var buffer = Data()
    mutating func push(_ chunk: Data) throws -> Data? {
        guard chunk.count <= AVistaSpec.limit - buffer.count else { throw AVistaFault.oversized }
        buffer.append(chunk)
        guard let split = buffer.firstIndex(of: 10) else {
            if buffer.count == AVistaSpec.limit { throw AVistaFault.oversized }
            return nil
        }
        guard split > buffer.startIndex, split == buffer.index(before: buffer.endIndex) else {
            throw AVistaFault.malformed
        }
        defer { buffer = Data() }
        return Data(buffer.dropLast())
    }
}

struct AVistaHello: Decodable {
    let sidecar_version, model_id, model_revision, model_sha256: String
    let devices: Devices
    let offline: Bool
    let max_duration_ms: Int
    struct Devices: Decodable {
        let cpu, mps: Bool
        // The current engine resolves "auto" to CPU, even when MPS is available.
        var choices: [String] {
            (cpu ? ["auto", "cpu"] : []) + (mps ? ["mps"] : [])
        }

        func accepts(_ choice: String) -> Bool {
            switch choice {
            case "cpu": return cpu
            case "mps": return mps
            case "auto": return cpu || mps
            default: return false
            }
        }
    }
}

struct AVistaResult: Decodable {
    let text, device, model_revision: String
    let frames_total, frames_mouth_detected: Int
    let sync_offset_ms: Double
    let timings_ms: Timings
    let peak_rss_bytes: Int?
    let warnings: [String]
    struct Timings: Decodable {
        let load, mouth, preprocess, inference, total: Double
        var valid: Bool {
            [load, mouth, preprocess, inference, total].allSatisfy { $0.isFinite && $0 >= 0 }
        }
    }
    var mouthPercent: Double { Double(frames_mouth_detected) / Double(frames_total) * 100 }
}

enum AVistaWire {
    static let codes: Set<String> = [
        "protocol_mismatch", "invalid_request", "input_missing", "input_invalid", "model_missing",
        "model_hash_mismatch", "dependency_missing", "device_unavailable", "face_not_found",
        "mouth_extraction_failed", "sync_invalid", "audio_too_long", "timeout", "cancelled",
        "inference_failed", "internal"
    ]
    // Parse before the liveness check: the child may send timeout and exit immediately.
    static func requireLive<T>(_ value: T, alive: Bool) throws -> T {
        guard alive else { throw AVistaFault.processDied }
        return value
    }
    struct Header: Decodable {
        let request_id, type: String
        let `protocol`: Int
    }
    private struct Rejection: Decodable {
        let code, safe_message: String
        let retryable: Bool
    }
    static func request(_ kind: String, id: UUID, dir: URL, clip: AVistaClip? = nil,
                        device: String = "auto") throws -> Data {
        var body: [String: Any] = ["type": kind, "request_id": id.uuidString.lowercased(), "protocol": 1]
        if kind == "transcribe", let clip, ["auto", "cpu", "mps"].contains(device) {
            try clip.validate()
            body["audio_path"] = dir.appendingPathComponent("audio.wav").path
            body["video_path"] = dir.appendingPathComponent(AVistaSpec.videoName).path
            body["audio_format"] = AVistaSpec.audioFormat
            body["duration_ms"] = clip.duration
            body["audio_start_offset_ms"] = clip.audioOffset
            body["video_start_offset_ms"] = clip.videoOffset
            body["video_fps"] = clip.fps
            body["extract_mouth"] = true
            body["device"] = device
            body["num_beams"] = 5
            body["max_new_tokens"] = 256
            body["deadline_ms"] = clip.deadlineMS
        } else if !["hello", "shutdown"].contains(kind) || clip != nil {
            throw AVistaFault.malformed
        }
        var data = try JSONSerialization.data(withJSONObject: body)
        data.append(10)
        guard data.count <= AVistaSpec.limit else { throw AVistaFault.oversized }
        return data
    }
    private static func check(_ data: Data, id: UUID, stage: AVistaStage) throws {
        let decoder = JSONDecoder()
        guard data.count < AVistaSpec.limit, String(data: data, encoding: .utf8) != nil,
              let h = try? decoder.decode(Header.self, from: data), h.protocol == 1,
              UUID(uuidString: h.request_id) == id else { throw AVistaFault(.malformed, at: stage) }
        if h.type == "error", let error = try? decoder.decode(Rejection.self, from: data),
           codes.contains(error.code) {
            if error.code == "timeout" { throw AVistaFault(.timeout, at: stage) }
            if error.code == "cancelled" { throw AVistaFault(.cancelled, at: stage) }
            throw AVistaFault(.remote, at: stage, code: error.code) // never display arbitrary safe_message
        }
        guard h.type == "result" else { throw AVistaFault(.malformed, at: stage) }
    }
    struct Identity {
        let revision, weights: String
        static let base = Identity(revision: AVistaSpec.revision, weights: AVistaSpec.weights)
    }
    // Running app has no mock switch. Tests can explicitly inject a fixture identity.
    static func hello(_ data: Data, id: UUID, pinned: Identity = .base) throws -> AVistaHello {
        try check(data, id: id, stage: .connect)
        guard let h = try? JSONDecoder().decode(AVistaHello.self, from: data),
              h.offline, h.model_id == AVistaSpec.model, h.devices.accepts("auto"),
              h.max_duration_ms == AVistaSpec.maxMS,
              h.sidecar_version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$"#,
                                     options: .regularExpression) != nil,
              h.model_revision.utf8.count == 40,
              h.model_revision.allSatisfy(\.isHexDigit),
              h.model_sha256.utf8.count == 64, h.model_sha256.allSatisfy(\.isHexDigit)
        else { throw AVistaFault.malformed }
        guard h.model_revision == pinned.revision, h.model_sha256 == pinned.weights
        else { throw AVistaFault.remote("model_hash_mismatch") }
        return h
    }
    static func result(_ data: Data, id: UUID, hello: AVistaHello, selected: String) throws -> AVistaResult {
        try check(data, id: id, stage: .transcribe)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj.keys.contains("peak_rss_bytes"),
              let r = try? JSONDecoder().decode(AVistaResult.self, from: data),
              r.model_revision == hello.model_revision, ["cpu", "mps"].contains(r.device),
              hello.devices.accepts(r.device), selected == "auto" || selected == r.device,
              r.frames_total > 0, (0...r.frames_total).contains(r.frames_mouth_detected),
              r.timings_ms.valid, r.sync_offset_ms.isFinite, (r.peak_rss_bytes ?? 1) > 0
        else { throw AVistaFault(.malformed, at: .transcribe) }
        guard abs(r.sync_offset_ms) <= Double(AVistaSpec.hostToleranceMS) else { throw AVistaFault(.sync, at: .transcribe) }
        return r
    }
}
#endif
