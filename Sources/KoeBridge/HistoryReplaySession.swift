#if os(macOS)
import Foundation
import KoeBridgeCore
import KoeBridgeEngines

@MainActor final class HistoryReplaySession {
    struct Collaborators {
        let prepareRead: () throws -> (RetainedAudioStore.ReplaySource, UInt64)
        let handleReadFailure: (Error, RetainedAudioStore.ReplaySource) -> Void
        let hasAsset: (TranscriptRecord.AudioAsset) -> Bool
        let updateRetention: (UInt64) -> Void
        let makeLocal: () -> LocalTranscribing
        let loadKey: (CredentialProvider) -> String?
        let vocabulary: () -> [String]
        let style: () -> TranscriptionStyle
        let japaneseHint: () -> Bool
        let makeAmiVoice: (String) -> AmiVoiceWebSocketConnection
        let recordExists: () -> Bool
        let append: (TranscriptRecord.Retranscription) -> Bool
        let setRecordID: (UUID?) -> Void
        let setStatus: (String) -> Void
    }

    private var replayJob = UUID()
    private var replayTask: Task<Void, Never>?
    private var replayLocal: LocalTranscribing?
    private var replayAmiVoice: AmiVoiceWebSocketConnection?
    static let amiVoiceReplayChunkBytes = 16 * 1_024

    static func streamReplayPCM(_ pcm: Data, through connection: AmiVoiceWebSocketConnection) async throws -> String {
        for offset in stride(from: pcm.startIndex, to: pcm.endIndex, by: amiVoiceReplayChunkBytes) {
            try Task.checkCancellation()
            let end = min(offset + amiVoiceReplayChunkBytes, pcm.endIndex)
            try await connection.sendAudio(Data(pcm[offset..<end]))
            await Task.yield()
        }
        try Task.checkCancellation()
        return try await connection.endAudioAndAwaitFinal()
    }

    func cancel() {
        replayJob = UUID()
        replayTask?.cancel(); replayTask = nil
        replayLocal?.cancel(); replayLocal = nil
        replayAmiVoice?.cancel(); replayAmiVoice = nil
    }

    func replay(engine: RecognitionMode, started: () -> Void, collaborators: @escaping () -> Collaborators?) {
        let job = UUID()
        replayJob = job
        started()
        replayTask = Task { [weak self] in
            guard let self else { return }
            guard replayJob == job, !Task.isCancelled else { return }
            guard let run = collaborators() else { return }
            defer {
                if replayJob == job {
                    run.setRecordID(nil)
                    replayLocal?.cancel(); replayLocal = nil
                    replayAmiVoice?.cancel(); replayAmiVoice = nil
                    replayTask = nil
                }
            }
            do {
                let (source, revision) = try run.prepareRead()
                let pcm: Data
                do { pcm = try await source.loadOnWorker() }
                catch {
                    guard replayJob == job, !Task.isCancelled else { return }
                    run.handleReadFailure(error, source)
                    throw error
                }
                guard replayJob == job, !Task.isCancelled,
                      run.hasAsset(source.asset) else { return }
                run.updateRetention(revision)
                guard replayJob == job, !Task.isCancelled else { return }
                let text: String
                var requiresReview = false
                switch engine {
                case .local:
                    guard pcm.count <= 50 * 32_000 else { throw RetainedAudioStore.ReplayError.localLimit }
                    let local = run.makeLocal()
                    replayLocal = local
                    try await local.start()
                    for offset in stride(from: 0, to: pcm.count, by: 3_200) {
                        try Task.checkCancellation()
                        try await local.appendRecoveryPCM(pcm, range: offset..<min(offset + 3_200, pcm.count))
                        await Task.yield()
                    }
                    let result = try await local.finishForReview()
                    text = result.text
                    requiresReview = result.requiresReview
                case .gemini:
                    guard let key = run.loadKey(.gemini) else { throw VoiceController.AppError.noKey }
                    text = try await GeminiAudioRechecker.recognize(pcm16LE: pcm,
                        vocabulary: run.vocabulary(), style: run.style(),
                        japaneseHint: run.japaneseHint(), apiKey: key, timeout: 60).text
                case .amivoice:
                    guard let key = run.loadKey(.amivoice) else { throw VoiceController.AppError.noAmiVoiceKey }
                    let connection = run.makeAmiVoice(key)
                    replayAmiVoice = connection
                    defer {
                        connection.cancel()
                        if replayAmiVoice === connection { replayAmiVoice = nil }
                    }
                    text = try await Self.streamReplayPCM(pcm, through: connection)
                }
                try Task.checkCancellation()
                guard replayJob == job, run.recordExists(), run.hasAsset(source.asset) else { return }
                // Keep the original delivery and the copied text intact. The label
                // remains visible next to this alternate result after relaunch.
                let label = engine.label + (requiresReview ? "（末尾未確定・要確認）" : "")
                let saved = run.append(.init(engine: label, text: text))
                if requiresReview {
                    run.setStatus(saved ? "末尾が未確定です。履歴の途中結果を確認してください" : "末尾が未確定です。途中結果は未保存です")
                } else {
                    run.setStatus(saved ? "再文字起こし結果を履歴に追加しました" : "再文字起こし結果は未保存です")
                }
            } catch {
                DiagnosticLog.record("audio replay recognition failed; category=\(VoiceController.failureCategory(error))")
                if replayJob == job, !Task.isCancelled {
                    run.setStatus(VoiceController.userFacingFailure(error, operation: "再文字起こし"))
                }
            }
        }
    }
}
#endif
