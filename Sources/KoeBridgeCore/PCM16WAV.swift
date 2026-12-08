import Foundation

/// Canonical recognition-input audio: mono, 16 kHz, signed PCM16 little endian.
public enum PCM16WAV {
    private static let headerSize = 44

    private static func makeHeader(pcmByteCount: UInt32) throws -> Data {
        let (riffSize, overflow) = pcmByteCount.addingReportingOverflow(36)
        guard !overflow else { throw GeminiRecheckWire.RecheckError.tooLarge }
        var header = Data(capacity: headerSize)
        func ascii(_ value: String) { header.append(contentsOf: value.utf8) }
        func u16(_ value: UInt16) {
            header.append(UInt8(truncatingIfNeeded: value))
            header.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        func u32(_ value: UInt32) {
            for offset in [0, 8, 16, 24] { header.append(UInt8(truncatingIfNeeded: value >> offset)) }
        }
        ascii("RIFF"); u32(riffSize); ascii("WAVE")
        ascii("fmt "); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        ascii("data"); u32(pcmByteCount)
        return header
    }

    public static func encode(_ pcm16LE: Data) throws -> Data {
        guard !pcm16LE.isEmpty, pcm16LE.count.isMultiple(of: 2) else {
            throw GeminiRecheckWire.RecheckError.invalidAudio
        }
        guard pcm16LE.count <= GeminiRecheckWire.maximumPCMBytes,
              let pcmByteCount = UInt32(exactly: pcm16LE.count) else {
            throw GeminiRecheckWire.RecheckError.tooLarge
        }
        let header = try makeHeader(pcmByteCount: pcmByteCount)
        var data = Data(capacity: headerSize + pcm16LE.count)
        data.append(header)
        data.append(pcm16LE)
        return data
    }

    /// Accept only our canonical header, including exact RIFF/data lengths.
    public static func extractPCM(_ wav: Data) throws -> Data {
        guard wav.count > headerSize, wav.count <= GeminiRecheckWire.maximumPCMBytes + headerSize else {
            throw GeminiRecheckWire.RecheckError.invalidAudio
        }
        let pcmCount = wav.count - headerSize
        guard pcmCount.isMultiple(of: 2), let pcmByteCount = UInt32(exactly: pcmCount) else {
            throw GeminiRecheckWire.RecheckError.invalidAudio
        }
        let expectedHeader = try makeHeader(pcmByteCount: pcmByteCount)
        guard wav.prefix(headerSize) == expectedHeader else {
            throw GeminiRecheckWire.RecheckError.invalidAudio
        }
        return Data(wav.dropFirst(headerSize))
    }
}
