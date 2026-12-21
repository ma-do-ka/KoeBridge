#if os(macOS)
import Foundation
import Darwin

struct AVistaTakeMetadata: Codable, Equatable {
    let take_id: String
    let exported_at: String
    let duration_ms: Int
    let audio_offset_ms: Int
    let video_offset_ms: Int
    let fps: Double
    let error_code: String?
    let frames_total: Int?
    let frames_mouth_detected: Int?
    let sync_offset_ms: Double?
    let device: String?
    let model_revision: String?
    let timing_load_ms: Double?
    let timing_mouth_ms: Double?
    let timing_preprocess_ms: Double?
    let timing_inference_ms: Double?
    let timing_total_ms: Double?
    let peak_rss_bytes: Int?

    static func make(takeID: UUID, clip: AVistaClip, result: AVistaResult,
                     exportedAt: String) -> AVistaTakeMetadata {
        make(takeID: takeID, clip: clip, outcome: .success(result), exportedAt: exportedAt)
    }

    static func make(takeID: UUID, clip: AVistaClip, outcome: Result<AVistaResult, AVistaFault>,
                     exportedAt: String) -> AVistaTakeMetadata {
        let result: AVistaResult?
        let code: String?
        switch outcome {
        case .success(let answer):
            result = answer
            code = nil
        case .failure(let fault):
            result = nil
            code = fault.recognitionCode
        }
        return AVistaTakeMetadata(
            take_id: takeID.uuidString.lowercased(),
            exported_at: exportedAt,
            duration_ms: clip.duration,
            audio_offset_ms: clip.audioOffset,
            video_offset_ms: clip.videoOffset,
            fps: clip.fps,
            error_code: code,
            frames_total: result?.frames_total,
            frames_mouth_detected: result?.frames_mouth_detected,
            sync_offset_ms: result?.sync_offset_ms,
            device: result?.device,
            model_revision: result?.model_revision,
            timing_load_ms: result?.timings_ms.load,
            timing_mouth_ms: result?.timings_ms.mouth,
            timing_preprocess_ms: result?.timings_ms.preprocess,
            timing_inference_ms: result?.timings_ms.inference,
            timing_total_ms: result?.timings_ms.total,
            peak_rss_bytes: result?.peak_rss_bytes
        )
    }
}

extension AVistaFault {
    // Never persist arbitrary peer messages, Error descriptions or result text.
    var recognitionCode: String {
        switch self {
        case .remote(let code) where AVistaWire.codes.contains(code): return code
        case .timeout: return "timeout"
        case .processDied: return "process_died"
        case .oversized: return "oversized"
        case .malformed: return "malformed"
        case .badFile: return "bad_file"
        case .teardown: return "teardown"
        case .cleanup: return "cleanup"
        case .sync: return "sync_invalid"
        case .cancelled: return "cancelled"
        default: return "internal"
        }
    }
}

enum AVistaMeasurement {
    private static func owned(_ path: URL, directory: Bool) -> Bool {
        var s = stat()
        guard lstat(path.path, &s) == 0, s.st_uid == geteuid() else { return false }
        return directory && (s.st_mode & S_IFMT) == S_IFDIR && (s.st_mode & 0o7777) == 0o700
    }

    private static func makeDirectory(_ path: URL) throws {
        guard mkdir(path.path, 0o700) == 0 || errno == EEXIST, owned(path, directory: true)
        else { throw AVistaFault.measurement }
    }

    /// The shared KoeBridge support folder may already exist with a looser mode
    /// (other stores create it at 0o755), so ownership is the requirement there;
    /// a parent writable by group or others is still rejected because its
    /// entries could be replaced. The strict 0o700 rule applies to the
    /// measurement folder itself.
    private static func ensureParent(_ path: URL) throws {
        if mkdir(path.path, 0o700) != 0 && errno != EEXIST { throw AVistaFault.measurement }
        var s = stat()
        guard lstat(path.path, &s) == 0, s.st_uid == geteuid(),
              (s.st_mode & S_IFMT) == S_IFDIR,
              (s.st_mode & 0o022) == 0 else { throw AVistaFault.measurement }
    }

    static func folder() throws -> URL {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                                     in: .userDomainMask).first else {
            throw AVistaFault.measurement
        }
        let parent = support.appendingPathComponent("KoeBridge", isDirectory: true)
        try ensureParent(parent)
        let measurement = parent.appendingPathComponent("AVistaMeasurement", isDirectory: true)
        try makeDirectory(measurement)
        return measurement
    }

    private static func write(_ data: Data, to fd: Int32) throws {
        let complete = data.withUnsafeBytes { bytes -> Bool in
            var offset = 0
            while offset < data.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), data.count - offset)
                if count > 0 {
                    offset += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard complete else {
            _ = close(fd)
            throw AVistaFault.measurement
        }
        guard close(fd) == 0 else { throw AVistaFault.measurement }
    }

    static func export(audio: URL, metadata: AVistaTakeMetadata, folder: URL) throws {
        guard UUID(uuidString: metadata.take_id) != nil else { throw AVistaFault.measurement }
        let wav = folder.appendingPathComponent("take-\(metadata.take_id).wav")
        let json = folder.appendingPathComponent("take-\(metadata.take_id).json")
        var wavCreated = false
        var jsonCreated = false
        var completed = false
        defer {
            if !completed {
                if wavCreated { _ = unlink(wav.path) }
                if jsonCreated { _ = unlink(json.path) }
            }
        }
        do {
            let audioData = try Data(contentsOf: audio)
            guard audioData.count <= AVistaSpec.audioLimit + 44 else { throw AVistaFault.measurement }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let metadataData = try encoder.encode(metadata)

            let wavFD = open(wav.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard wavFD >= 0 else { throw AVistaFault.measurement }
            wavCreated = true
            try write(audioData, to: wavFD)

            let jsonFD = open(json.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard jsonFD >= 0 else { throw AVistaFault.measurement }
            jsonCreated = true
            try write(metadataData, to: jsonFD)
            completed = true
        } catch {
            throw AVistaFault.measurement
        }
    }
}
#endif
