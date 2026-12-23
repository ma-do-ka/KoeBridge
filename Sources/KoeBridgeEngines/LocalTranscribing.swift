#if os(macOS)
import Foundation
import AVFAudio
import KoeBridgeCore

@MainActor public protocol LocalTranscribing: AnyObject {
    var transcript: String { get }
    var onUpdate: ((RecognitionPreview) -> Void)? { get set }
    var requiresSpeechAuthorization: Bool { get }
    func start() async throws
    func appendPCM16(_ data: Data) throws
    func appendRecoveryPCM(_ data: Data, range: Range<Int>) async throws
    func endAudioAndAwaitFinal() async throws -> String
    func cancel()
}

public enum LocalFinalizationHold: LocalizedError {
    case unconfirmedTail
    public var errorDescription: String? { "末尾が未確定のため、自動入力を中止しました" }
}

public extension LocalTranscribing {
    /// Only for history replay and meetings. Never use for automatic delivery.
    func finishForReview() async throws -> (text: String, requiresReview: Bool) {
        do {
            let final = try await endAudioAndAwaitFinal()
            try Task.checkCancellation()
            return (final, false)
        } catch LocalFinalizationHold.unconfirmedTail {
            try Task.checkCancellation()
            let partial = transcript
            guard !partial.allSatisfy(\.isWhitespace) else { throw LocalFinalizationHold.unconfirmedTail }
            return (partial, true)
        }
    }
}

enum LocalPCM {
    static func buffer(_ data: Data, range: Range<Int>, format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        typealias LocalError = AppleLocalTranscriber.LocalError
        guard range.count.isMultiple(of: 2), range.count / 2 <= Int(AVAudioFrameCount.max) else {
            throw LocalError.recognitionFailure("音声データの形式が不正です")
        }
        let frames = AVAudioFrameCount(range.count / 2)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let pointer = buffer.int16ChannelData?.pointee else {
            throw LocalError.recognitionFailure("音声データを認識用に準備できませんでした")
        }
        buffer.frameLength = frames
        data.withUnsafeBytes { src in
            guard let base = src.baseAddress else { return }
            memcpy(pointer, base.advanced(by: range.lowerBound - data.startIndex), range.count)
        }
        return buffer
    }
    static func recoveryBuffer(_ data: Data, range: Range<Int>, format: AVAudioFormat) async throws -> AVAudioPCMBuffer {
        try buffer(data, range: range, format: format)
    }
}

@MainActor public enum LocalTranscriberFactory {
    public static func make(mode: AppleRecognitionMode) -> LocalTranscribing {
        if #available(macOS 26, *) {
            EngineDiagnostics.record("local backend: speechAnalyzer mode=\(mode.rawValue)")
            return SpeechAnalyzerTranscriber(mode: mode)
        }
        EngineDiagnostics.record("local backend: sfSpeech")
        return AppleLocalTranscriber()
    }
}
#endif
