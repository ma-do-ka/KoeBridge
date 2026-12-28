#if os(macOS)
import Foundation
import KoeBridgeCore
import KoeBridgeEngines

enum RecognitionMode: String, CaseIterable, Identifiable {
    case gemini, amivoice, local
    var id: String { rawValue }
    var shortLabel: String {
        switch self {
        case .gemini: return "Gemini"
        case .amivoice: return "AmiVoice"
        case .local: return "Apple"
        }
    }
    var label: String {
        switch self {
        case .gemini: return "Gemini 3.5 Transcribe Live"
        case .amivoice: return "AmiVoice API"
        case .local: return "Apple オンデバイス（無料）"
        }
    }
    /// Human-readable picker label only: keep persisted engine identifiers and history names unchanged.
    var settingsLabel: String {
        switch self {
        case .gemini: return "Gemini API（オンライン認識）"
        case .amivoice: return "AmiVoice API（日本語クラウド）"
        case .local: return "Apple（Mac内で認識・無料）"
        }
    }
    var diagnosticToken: InputDiagnosticEvent.Token {
        switch self {
        case .gemini: return .gemini
        case .amivoice: return .amivoice
        case .local: return .apple
        }
    }
}

/// All mutable resources belong to one utterance, not to the UI singleton.
/// A completed recording can therefore finalize while another is capturing.
@MainActor final class DictationTake {
    let id = UUID()
    let requestedAt = Date()
    let preferred: RecognitionMode
    let style: TranscriptionStyle
    let japaneseHint: Bool
    let vocabulary: [String]
    let shouldPaste: Bool
    let options: TranscriptionOptions
    var appBundleIdentifier: String?
    var appProfileName: String?
    var usedMode: String
    let normalizeJapaneseSpacing: Bool
    let snippets: [SnippetRule]

    private let localVocabulary: LocalVocabularyCorrection?
    private var vocabularyCorrected = false

    func adoptFinalText(_ text: String) -> String {
        let original = normalizeSpacing(text)
        guard successfulEngine == .local, options.registeredVocabularyEnabled,
              commandCandidate == nil, transformSelection == nil, !isFixLastInput,
              let localVocabulary else { return original }
        let corrected = localVocabulary.correct(original, snippets: snippets)
        vocabularyCorrected = corrected != original
        return corrected
    }

    func normalizeSpacing(_ text: String) -> String {
        guard commandCandidate == nil, transformSelection == nil, !isFixLastInput else { return text }
        return JapaneseDictationSpacing.adopt(text, enabled: normalizeJapaneseSpacing, protectedTerms: snippets.map(\.trigger) + vocabulary)
    }

    var postProcessEnabled = false
    var postProcessMode: PostProcessingMode = .tidy
    var postProcessOriginal: String?
    var postProcessTask: Task<Void, Never>?
    var voiceCommandsEnabled = false
    var enabledVoiceCommands: Set<VoiceCommandID> = []
    var commandCandidate: VoiceCommandID?
    var isFixLastInput = false
    var transformSelection: String?
    var capturedContext: CapturedContext?
    var target: InsertionTarget?
    // Only reports received while this take is pending participate. A newly
    // started take does not inherit an earlier take's unconfirmed submission.
    private var allowsSettledDictation: Bool { commandCandidate == nil && transformSelection == nil && !isFixLastInput }
    var applicableSettledPredecessors: [TextInsertion.SettledUnconfirmedPredecessor] {
        allowsSettledDictation ? settledUnconfirmedInputTargets : []
    }

    func hasPriorBlock(for candidate: InsertionTarget) -> Bool {
        let adjudicated = TextInsertion.adjudicatePredecessors(
            for: candidate, takeStart: target,
            unverifiedPredecessors: unverifiedInputTargets,
            settledUnconfirmedPredecessors: applicableSettledPredecessors)
        if adjudicated.startBlocks || adjudicated.hasHardUnverified {
            return true
        }
        if !allowsSettledDictation,
           settledUnconfirmedInputTargets.contains(where: { candidate.sameElement(as: $0.target) }) {
            return true
        }
        return false
    }

    var unverifiedInputTargets: [InsertionTarget] = []
    var settledUnconfirmedInputTargets: [TextInsertion.SettledUnconfirmedPredecessor] = []
    var targetCaptureReason = "not_attempted"
    var mic: MicrophoneCapture?
    var continuation: AsyncStream<CapturePacket>.Continuation?
    var rescueAudio: RescueAudioSummary?
    var rescueCloudEngine: RecognitionMode?
    /// The controller supplies its session logger so fixture takes can keep
    /// ordinary rescue breadcrumbs in their dedicated diagnostic output.
    var recordSession: (() -> String) -> Void = { DiagnosticLog.record($0()) }

    var startupTask: Task<Void, Never>?
    var worker: Task<Void, Never>?
    var permissionTask: Task<Void, Never>?
    var recordingStart: ContinuousClock.Instant?
    var effectiveMode: RecognitionMode?
    var recordingDeadline: ContinuousClock.Instant? {
        let modeSeconds: Int
        switch effectiveMode ?? preferred {
        case .gemini, .amivoice: modeSeconds = 480
        case .local: modeSeconds = Self.maximumLocalRecordingSeconds
        }
        let seconds = transformSelection != nil ? 30 : modeSeconds
        return recordingStart?.advanced(by: .seconds(seconds))
    }
    var recordingTimeout: Task<Void, Never>?
    func scheduleRecordingTimeout(onDeadline: @escaping @MainActor () -> Void) {
        guard let deadline = recordingDeadline else { return }
        recordingTimeout?.cancel()
        recordingTimeout = Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            if !Task.isCancelled { onDeadline() }
        }
    }
    var finalizationTimeout: Task<Void, Never>?
    var cloud: GeminiLiveConnection?
    var amiVoice: AmiVoiceWebSocketConnection?
    /// Engine configured at connection setup; survives `amiVoice` being released
    /// so usage rows keep their variant, as in MeetingSession.
    var amiVoiceEngine: AmiVoiceEngine?
    var local: LocalTranscribing?
    var audioIntegrity = AudioIntegrityState()
    var retainAudioGeneration: UUID?
    var audioBackup = Data()
    var captureDrainedCleanly = false
    nonisolated static let maximumLocalRecordingSeconds = 150
    // 16 kHz mono PCM16 (2 bytes per frame).
    static let maximumRescueBytes = maximumLocalRecordingSeconds * 32_000

    func transcribeLive<Chunk: LivePCMChunk>(
        _ stream: AsyncStream<Chunk>,
        cloudEngine: RecognitionMode = .gemini,
        budgetExceeded: (@MainActor () -> Bool)? = nil,
        send: (Data) async throws -> Void,
        finish: () async throws -> String,
        rescue: () async throws -> String
    ) async throws -> String {
        func isBudgetExceeded() -> Bool {
            if let budgetExceeded { return budgetExceeded() }
            switch cloudEngine {
            case .gemini: return cloud?.assembler.exceededFinalBudget == true
            case .amivoice: return amiVoice?.assembler.exceededFinalBudget == true
            case .local: return false
            }
        }
        func isBudgetExceededError(_ error: Error) -> Bool {
            if case GeminiLiveConnection.ConnectionError.finalBudgetExceeded = error { return true }
            if case AmiVoiceWebSocketConnection.ConnectionError.finalBudgetExceeded = error { return true }
            return false
        }
        func budgetExceededError() -> Error {
            switch cloudEngine {
            case .gemini: return GeminiLiveConnection.ConnectionError.finalBudgetExceeded
            case .amivoice: return AmiVoiceWebSocketConnection.ConnectionError.finalBudgetExceeded
            case .local: return VoiceController.AppError.connectionLost
            }
        }

        var sendFailed = false
        for await packet in stream {
            let chunk = packet.pcm
            guard !finished, !Task.isCancelled else { throw CancellationError() }
            audioBackup.append(chunk)
            rescueAudio?.retain(bytes: chunk.count, sequence: packet.producerSequence)
            if !sendFailed {
                do { try await send(chunk) }
                catch {
                    try Task.checkCancellation()
                    if isBudgetExceeded() || isBudgetExceededError(error) { throw budgetExceededError() }
                    sendFailed = true
                    if cloudEngine == .amivoice { amiVoice?.cancel() }
                }
            }
            if sendFailed && audioBackup.count > Self.maximumRescueBytes {
                guard audioIntegrity.droppedChunks == 0 else { throw VoiceController.AppError.audioDropped }
                throw VoiceController.AppError.localRecoveryTooLong
            }
        }
        try Task.checkCancellation()
        guard !finished else { throw CancellationError() }
        guard audioIntegrity.droppedChunks == 0 else { throw VoiceController.AppError.audioDropped }
        if !sendFailed {
            do {
                let text = try await finish()
                successfulEngine = cloudEngine
                return text
            } catch {
                try Task.checkCancellation()
                if isBudgetExceeded() || isBudgetExceededError(error) { throw budgetExceededError() }
                if cloudEngine == .amivoice { amiVoice?.cancel() }
            }
        }
        if isBudgetExceeded() { throw budgetExceededError() }
        guard !finished else { throw CancellationError() }
        guard captureDrainedCleanly, stoppingAt != nil, audioIntegrity.droppedChunks == 0 else {
            throw VoiceController.AppError.audioDropped
        }
        guard audioBackup.count <= Self.maximumRescueBytes else {
            throw VoiceController.AppError.localRecoveryTooLong
        }
        recordSession { "\(cloudEngine.rawValue) transmit failed; attempting Apple on-device recovery" }
        rescueCloudEngine = cloudEngine
        let text = try await rescue()
        inputDiagnostics?.sample(.appleRaw, text)
        successfulEngine = .local
        return text
    }

    /// Rescue evidence starts only once PCM has actually entered Apple's
    /// recognizer. Failures while waiting for recovery ownership or permission
    /// therefore do not produce an audio row or stage rows.
    func rescuePlaybackStarted() {
        guard rescueCloudEngine == .gemini else { return }
        guard let audio = rescueAudio else { return }
        inputDiagnostics?.beginRescue(audio: audio, bytes: audioBackup.count,
                                      dropped: audioIntegrity.droppedChunks)
    }

    var geminiAttempted = false
    var amiVoiceAttempted = false
    var appleAttempted = false
    var fellBackToApple = false
    var geminiStartedAt: Date?
    var amiVoiceStartedAt: Date?
    var appleStartedAt: Date?
    var appleAudioBytes = 0
    var successfulEngine: RecognitionMode?
    var partialText = ""
    // Display state only; delivery and review continue to use whole-take results.
    var startupPreview = StartupPreviewPolicy()
    var previewPublicationTask: Task<Void, Never>?
    var previewFinalizedText = ""
    var previewVolatileText = ""
    var startedAt: Date?
    var stoppingAt: Date?
    var firstPreviewAt: Date?
    var finished = false
    var automaticDeliverySuppressed = false
    var reviewSession: DictationReviewSession?
    /// R-03 文節ストリーミング (B-2 Soft Commit). Created per take when the
    /// setting snapshot allows it; discarded in releaseResources. Sentence
    /// work never crosses into the next take.
    var streaming: TakeStreamingContext?
    var historyRecordID: UUID?
    var inputDiagnostics: InputDiagnosticTrace?
    var acousticEvidence = AudioActivityMeter().evidence
    var acousticReviewRequired = false
    /// Provenance of the final transcript for the acoustic-review policy.
    /// In the .uncertain band a non-empty transcript releases the hold
    /// when it came from a cloud engine or from the on-device rescue used
    /// after a cloud engine failed (owner decision 2026-12-09: on the
    /// rescue path the alternative is losing the dictation entirely).
    /// A primary on-device result still never corroborates speech.
    var transcriptSource: AudioActivityPolicy.TranscriptSource {
        switch successfulEngine {
        case .gemini, .amivoice: return .cloud
        case .local: return fellBackToApple ? .onDeviceRescue : .onDevice
        case nil: return .none
        }
    }
    var resolvedAtUptime: TimeInterval?

    let appleRecognitionMode: AppleRecognitionMode

    init(preferred: RecognitionMode, style: TranscriptionStyle, japaneseHint: Bool,
         vocabulary: [String], shouldPaste: Bool, options: TranscriptionOptions,
         normalizeJapaneseSpacing: Bool = true, snippets: [SnippetRule] = [],
         appleRecognitionMode: AppleRecognitionMode = .accuracy,
         localVocabulary: LocalVocabularyCorrection? = nil) {
        self.localVocabulary = localVocabulary
        self.appleRecognitionMode = appleRecognitionMode
        self.normalizeJapaneseSpacing = normalizeJapaneseSpacing
        self.snippets = snippets
        self.preferred = preferred
        self.style = style
        self.japaneseHint = japaneseHint
        self.vocabulary = vocabulary
        self.shouldPaste = shouldPaste
        self.options = options
        self.usedMode = preferred.label
    }

    /// Unlike replay and meeting, automated delivery always requires a final.
    func finishLocalDictation(using recognizer: LocalTranscribing) async throws -> String {
        let final = try await recognizer.endAudioAndAwaitFinal()
        try Task.checkCancellation()
        guard !finished else { throw CancellationError() }
        successfulEngine = .local
        return final
    }

    var recoverableText: String {
        let cloudRecovery = [cloud?.assembler.recoveryText, amiVoice?.assembler.recoveryText]
            .compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return TranscriptRecovery.text(preferred: appleAttempted ? .local : .cloud,
                                       cloud: cloudRecovery,
                                       local: local?.transcript, preview: partialText)
    }

    var review: TranscriptReview? {
        let review = recognitionReview
        guard vocabularyCorrected else { return review }
        return TranscriptReview(status: review?.status ?? .checked,
            note: (review?.note ?? "") + "端末内の語彙補正あり。",
            originalText: review?.originalText, alternativeText: review?.alternativeText)
    }

    private var recognitionReview: TranscriptReview? {
        guard acousticReviewRequired else { return reviewSession?.record }
        if let record = reviewSession?.record, record.status == .needsReview { return record }
        return TranscriptReview(
            status: .needsReview,
            note: "録音音声から発話に十分な根拠が得られませんでした。誤認識の可能性があるため、自動入力せず履歴で確認できます。",
            originalText: reviewSession?.record?.originalText,
            alternativeText: reviewSession?.record?.alternativeText)
    }

    /// Snapshot before resources are released. No transcript, PCM, platform
    /// error details, or credentials are included in the persisted counters.
    func usageSamples(recognizedText: String?, cancelled: Bool) -> (engines: [EngineUsageSample], tokens: [GeminiTokenSample]) {
        let fallbackTime = startedAt ?? Date()
        func outcome(for mode: RecognitionMode) -> UsageOutcome {
            if recognizedText?.isEmpty == false && successfulEngine == mode { return .success }
            return cancelled ? .cancelled : .failure
        }
        var rows: [EngineUsageSample] = []
        if geminiAttempted {
            rows.append(EngineUsageSample(at: geminiStartedAt ?? fallbackTime, engine: .gemini,
                                          audioSeconds: Double(cloud?.sentAudioBytes ?? 0) / 32_000,
                                          outcome: outcome(for: .gemini)))
        }
        if amiVoiceAttempted {
            let speechSeconds: Double? = amiVoice.flatMap { conn -> Double? in
                if conn.speechDurationMS > 0 { return conn.speechDurationSeconds }
                if conn.assembler.endAcknowledged && conn.assembler.finalCount == 0 { return 0.0 }
                return nil
            }
            rows.append(EngineUsageSample(at: amiVoiceStartedAt ?? fallbackTime, engine: .amivoice,
                                          audioSeconds: Double(amiVoice?.sentAudioBytes ?? 0) / 32_000,
                                          outcome: outcome(for: .amivoice),
                                          speechSeconds: speechSeconds,
                                          engineVariant: amiVoice?.engine.rawValue ?? amiVoiceEngine?.rawValue))
        }
        if appleAttempted {
            rows.append(EngineUsageSample(at: appleStartedAt ?? fallbackTime, engine: .apple,
                                          audioSeconds: Double(appleAudioBytes) / 32_000,
                                          outcome: outcome(for: .local), fallback: fellBackToApple))
        }
        if let usage = reviewSession?.usage, let startedAt = usage.startedAt {
            rows.append(EngineUsageSample(at: startedAt, engine: .gemini,
                                          audioSeconds: Double(usage.audioBytes) / 32_000,
                                          outcome: usage.succeeded ? .success : (cancelled ? .cancelled : .failure),
                                          purpose: .audioRecheck))
        }
        return (rows, (cloud?.tokenSamples ?? []) + (reviewSession?.usage.tokens ?? []))
    }

    func resetPreviewPublication() {
        previewPublicationTask?.cancel()
        previewPublicationTask = nil
        startupPreview.reset()
    }

    func releaseResources() {
        resetPreviewPublication()
        startupTask?.cancel()
        startupTask = nil
        postProcessTask?.cancel()
        permissionTask?.cancel()
        recordingTimeout?.cancel()
        finalizationTimeout?.cancel()
        worker?.cancel()
        reviewSession?.cancel()
        streaming?.cancel()
        streaming = nil
        // A capture may still be preparing; late callbacks are gated by
        // 'finished', and the original startup task releases its own mic.
        mic?.stop(.cancelled) { _ in }
        mic = nil
        continuation?.finish()
        continuation = nil
        cloud?.cancel()
        cloud = nil
        amiVoice?.cancel()
        amiVoice = nil
        local?.cancel()
        local = nil
        audioBackup.removeAll(keepingCapacity: false)
    }
}
#endif
