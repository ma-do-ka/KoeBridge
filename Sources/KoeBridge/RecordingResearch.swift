#if os(macOS)
import Foundation
import KoeBridgeCore

struct RecordingSummary {
    var takes = 0, failed = 0, gaps = 0
    var missingNS = 0.0
    var byTake: [RecordKey: RecordCadence] = [:]
}

extension RecordingStore {
    /// Read only. Cross-check the index against disk, including unindexed takes.
    func inspect() throws -> RecordingSummary {
        let keys: [RecordKey] = try rows(indexURL)
        var remaining = Set(keys)
        guard remaining.count == keys.count else { throw RecordFailure.invalid }
        var result = RecordingSummary()
        for s in try catalog() {
            for url in try children(folder(s.id).appendingPathComponent("takes")) {
                let m: RecordManifest = try read(url.appendingPathComponent("manifest.json"))
                let frames: [RecordFrame] = try rows(url.appendingPathComponent("frames.jsonl"))
                let asr: RecordASR = try read(url.appendingPathComponent("asr.json"))
                let pcm = try PCM16WAV.extractPCM(Data(contentsOf: url.appendingPathComponent("audio.wav")))
                guard remaining.remove(m.key) != nil, m.key.session == s.id, String(m.key.take) == url.lastPathComponent,
                      m.devices == s.devices, m.consentID == s.consent.id, asr.engine == m.engine,
                      try size(url.appendingPathComponent("video.mp4")) > 0,
                      frames.count == m.frameCount, frames.contains(where: { !$0.dropped }),
                      m.start.mono_ns >= s.start.mono_ns, m.audioStart.mono_ns >= m.start.mono_ns,
                      try m.start.at(m.audioStart.mono_ns) == m.audioStart,
                      try m.start.at(m.audioEnd.mono_ns) == m.audioEnd,
                      m.audioEnd.mono_ns - m.audioStart.mono_ns == Int64(pcm.count / 2) * 62500,
                      asr.start.mono_ns >= m.audioEnd.mono_ns, asr.end.mono_ns >= asr.start.mono_ns,
                      RecordTime.iso.date(from: asr.start.wall_iso) != nil, RecordTime.iso.date(from: asr.end.wall_iso) != nil
                else { throw RecordFailure.invalid }
                var previous: Int64 = -1
                for (i, f) in frames.enumerated() {
                    guard f.frame == i, f.mono_ns > previous, f.mono_ns <= asr.start.mono_ns,
                          try m.start.at(f.mono_ns).wall_iso == f.wall_iso else { throw RecordFailure.invalid }
                    previous = f.mono_ns
                }
                let stats = RecordCadence.measure(frames)
                guard stats == m.cadence else { throw RecordFailure.invalid }
                result.byTake[m.key] = stats
                result.takes += 1
                result.failed += stats.passed ? 0 : 1
                result.gaps += stats.gaps
                result.missingNS += stats.missingNS
            }
        }
        guard remaining.isEmpty else { throw RecordFailure.invalid }
        return result
    }
}
#endif
