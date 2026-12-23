#if os(macOS)
import Foundation
import AVFoundation
import Speech
import KoeBridgeCore

@available(macOS 26, *)
@MainActor public final class SpeechAnalyzerTranscriber: LocalTranscribing {
    private typealias LocalError = AppleLocalTranscriber.LocalError
    public let requiresSpeechAuthorization = false
    private var state = LocalRecognitionState()
    public var transcript: String { state.transcript }
    public var onUpdate: ((RecognitionPreview) -> Void)?
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var finalizationTask: Task<Void, Never>?
    private var converter: AVAudioConverter?
    private let audioFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                            sampleRate: 16_000, channels: 1, interleaved: true)!

    public let mode: AppleRecognitionMode
    private static let finalizationTimeout: Duration = .seconds(5)

    var preset: SpeechTranscriber.Preset {
        switch mode {
        case .speed: return .progressiveTranscription
        case .accuracy: return .transcription
        }
    }

    public init(mode: AppleRecognitionMode) {
        self.mode = mode
    }

    public func start() async throws {
        guard state.beginAuthorization() else {
            if state.phase == .cancelled { throw CancellationError() }
            throw LocalError.unavailable
        }
        do {
            try checkStartupCancellation()
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")) else {
                throw LocalError.unavailable
            }
            try checkStartupCancellation()
            let transcriber = SpeechTranscriber(locale: locale, preset: preset)
            do {
                if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try checkStartupCancellation()
                    EngineDiagnostics.record("speechAnalyzer asset install")
                    try await installation.downloadAndInstall()
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                EngineDiagnostics.record(DiagnosticLogPolicy.failure("speechAnalyzer failed", error: error))
                throw LocalError.recognitionFailure(UserFacingErrorMessage.message(for: error, operation: "ローカル音声認識"))
            }
            try checkStartupCancellation()
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
                  let converter = AVAudioConverter(from: audioFormat, to: format) else {
                throw LocalError.unavailable
            }
            try checkStartupCancellation()
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            self.converter = converter
            self.continuation = continuation
            self.analyzer = analyzer
            guard state.beginRecognition() else { throw CancellationError() }
            resultsTask = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        guard let self, self.state.acceptsUpdates, !Task.isCancelled else { return }
                        let text = String(result.text.characters)
                        self.receiveSegment(text, finalized: result.isFinal)
                    }
                    guard let self, !Task.isCancelled else { return }
                    if self.state.phase == .finishing {
                        if self.state.analyzerFinished(.resultsEnded) { self.onUpdate?(self.state.preview) }
                    } else if self.state.acceptsAudio {
                        self.state.receiveFailure(LocalError.endedBeforeAudio.localizedDescription)
                    }
                } catch {
                    EngineDiagnostics.record(DiagnosticLogPolicy.failure("speechAnalyzer results failed", error: error))
                    self?.state.receiveFailure(UserFacingErrorMessage.message(for: error, operation: "ローカル音声認識"))
                }
            }
            try await analyzer.start(inputSequence: stream)
            try checkStartupCancellation()
        } catch {
            cancel()
            throw error
        }
    }

    private func checkStartupCancellation() throws {
        try Task.checkCancellation()
        guard state.phase != .cancelled else { throw CancellationError() }
    }

    private func receiveSegment(_ text: String, finalized: Bool) {
        // Notify on every accepted provider update, including stability-only changes.
        if state.receiveSegment(text, finalized: finalized) {
            onUpdate?(state.preview)
        }
    }

    public func appendPCM16(_ data: Data) throws {
        if state.phase == .cancelled { throw CancellationError() }
        if let failure = state.failure { throw LocalError.recognitionFailure(failure) }
        guard let continuation, let converter else { throw LocalError.unavailable }
        guard !data.isEmpty else { return }
        guard state.acceptsAudio else { throw LocalError.endedBeforeAudio }
        let buffer = try LocalPCM.buffer(data, range: data.startIndex..<data.endIndex, format: audioFormat)
        try convertAndYield(buffer, converter: converter, continuation: continuation)
    }

    // Drain every converter output, including any resampling tail at end of input.
    private func convertAndYield(_ input: AVAudioPCMBuffer?, converter: AVAudioConverter,
                                 continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        do {
            try Self.convert(input, converter: converter) { try Self.yield($0, to: continuation) }
        }
        catch let failure as ConversionFailure { throw report(failure) }
    }

    private struct ConversionFailure: Error { let cause: NSError }

    private func report(_ failure: ConversionFailure) -> LocalError {
        EngineDiagnostics.record("speechAnalyzer audio conversion failed: \(failure.cause.localizedDescription)")
        return .recognitionFailure(UserFacingErrorMessage.message(for: failure.cause, operation: "音声データの変換"))
    }

    private nonisolated static func convertRecovery(_ data: Data, range: Range<Int>, format: AVAudioFormat,
        converter: AVAudioConverter) async throws -> [AnalyzerInput] {
        try Task.checkCancellation()
        let buffer = try LocalPCM.buffer(data, range: range, format: format)
        var converted: [AnalyzerInput] = []
        try convert(buffer, converter: converter) { converted.append($0) }
        return converted
    }

    private nonisolated static func convert(_ input: AVAudioPCMBuffer?, converter: AVAudioConverter,
        consume: (AnalyzerInput) throws -> Void) throws {
        let capacity = ceil(Double(input?.frameLength ?? 1024) * converter.outputFormat.sampleRate / converter.inputFormat.sampleRate) + 256
        guard capacity <= Double(AVAudioFrameCount.max) else {
            throw LocalError.recognitionFailure("音声データの形式が不正です")
        }
        var supplied = false
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                                frameCapacity: AVAudioFrameCount(capacity)) else {
                throw LocalError.recognitionFailure("音声データを認識用に準備できませんでした")
            }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if let input, !supplied {
                    supplied = true
                    inputStatus.pointee = .haveData
                    return input
                }
                inputStatus.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let error {
                throw ConversionFailure(cause: error)
            }
            if status == .error { throw LocalError.recognitionFailure("音声データを変換できませんでした") }
            if output.frameLength > 0 {
                try consume(AnalyzerInput(buffer: output))
            }
            if status != .haveData { return }
        }
    }

    private nonisolated static func yield(_ input: AnalyzerInput, to continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        if case .terminated = continuation.yield(input) { throw LocalError.endedBeforeAudio }
    }

    public func appendRecoveryPCM(_ data: Data, range: Range<Int>) async throws {
        if state.phase == .cancelled { throw CancellationError() }
        if let failure = state.failure { throw LocalError.recognitionFailure(failure) }
        guard let converter, let continuation else { throw LocalError.unavailable }
        guard state.acceptsAudio else { throw LocalError.endedBeforeAudio }
        let converted: [AnalyzerInput]
        do {
            converted = try await Self.convertRecovery(data, range: range, format: audioFormat,
                                                        converter: converter)
        } catch let failure as ConversionFailure { throw report(failure) }
        try Task.checkCancellation()
        if state.phase == .cancelled { throw CancellationError() }
        if let failure = state.failure { throw LocalError.recognitionFailure(failure) }
        guard state.acceptsAudio else { throw LocalError.endedBeforeAudio }
        for input in converted { try Self.yield(input, to: continuation) }
    }

    public func endAudioAndAwaitFinal() async throws -> String {
        if state.phase == .cancelled { throw CancellationError() }
        guard let analyzer, let continuation, let converter else { throw LocalError.unavailable }
        if state.endAudio() {
            do {
                try convertAndYield(nil, converter: converter, continuation: continuation)
            } catch {
                EngineDiagnostics.record(DiagnosticLogPolicy.failure("speechAnalyzer audio drain failed", error: error))
                state.receiveFailure((error as? LocalError)?.errorDescription
                    ?? UserFacingErrorMessage.message(for: error, operation: "音声データの変換"))
                continuation.finish()
                throw error
            }
            continuation.finish()
            // Keep the framework await inside the same five-second deadline as
            // the results stream. A hung finalize must never return a partial.
            finalizationTask = Task { [weak self] in
                do {
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                    if let self, self.state.analyzerFinished(.finalizeSucceeded) { self.onUpdate?(self.state.preview) }
                } catch {
                    EngineDiagnostics.record(DiagnosticLogPolicy.failure("speechAnalyzer finalization failed", error: error))
                    self?.state.receiveFailure(UserFacingErrorMessage.message(for: error, operation: "ローカル音声認識の確定"))
                }
            }
        }
        let waitStarted = ContinuousClock.now
        let deadline = waitStarted.advanced(by: Self.finalizationTimeout)
        defer {
            let elapsed = waitStarted.duration(to: .now).components
            let milliseconds = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
            EngineDiagnostics.record("speechAnalyzer finalization mode=\(mode.rawValue) wait_ms=\(milliseconds) phase=\(state.phase)")
        }
        while state.phase == .finishing && ContinuousClock.now < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(25))
        }
        try Task.checkCancellation()
        if state.phase == .cancelled { throw CancellationError() }
        if state.hasUnconfirmedTail { throw LocalFinalizationHold.unconfirmedTail }
        if let failure = state.failure { throw LocalError.recognitionFailure(failure) }
        guard state.isFinal else { throw LocalError.finalizationTimeout }
        guard !transcript.isEmpty else { throw LocalError.empty(nil) }
        return transcript
    }

    public func cancel() {
        // Mark cancellation before the framework can issue its final callback.
        state.cancel()
        resultsTask?.cancel()
        resultsTask = nil
        finalizationTask?.cancel()
        finalizationTask = nil
        continuation?.finish()
        continuation = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
        converter = nil
        onUpdate = nil
    }
}
#endif
