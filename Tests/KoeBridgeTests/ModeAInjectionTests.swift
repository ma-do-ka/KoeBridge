#if os(macOS)
import Foundation
import Speech
import Testing
import KoeBridgeCore
@testable import KoeBridgeEngines
@testable import KoeBridge

@MainActor struct AppleRecognitionFactoryTests {
    @Test func factoryInjectsPresetForBothModes() throws {
        if #available(macOS 26, *) {
            let speed = try #require(LocalTranscriberFactory.make(mode: .speed) as? SpeechAnalyzerTranscriber)
            let accuracy = try #require(LocalTranscriberFactory.make(mode: .accuracy) as? SpeechAnalyzerTranscriber)
            #expect(speed.mode == .speed)
            #expect(speed.preset == .progressiveTranscription)
            #expect(accuracy.mode == .accuracy)
            #expect(accuracy.preset == .transcription)
        } else {
            for mode in AppleRecognitionMode.allCases {
                #expect(LocalTranscriberFactory.make(mode: mode) is AppleLocalTranscriber)
            }
        }
    }
}

// Synthetic input only. No devices, provider, pasteboard, real posting,
// or expectations capturing arguments. Controller storage is an isolated
// temporary directory. Failures carry a source line only.
private struct MAStop: Error { let line: Int }
private func verifyMA(_ passed: Bool, _ line: Int = #line) throws {
    if !passed { throw MAStop(line: line) }
}
private enum MARoute: CaseIterable {
    case prepareLocal, primaryLocal, replayAfterSend, replayAfterFinish
    var replay: Bool { self == .replayAfterSend || self == .replayAfterFinish }
}
private enum MACloud: CaseIterable {
    case none, gemini, amiVoice
    var mode: RecognitionMode {
        switch self { case .none: return .local; case .gemini: return .gemini; case .amiVoice: return .amivoice }
    }
}
private enum MABackend: CaseIterable { case legacy, analyzer }
private enum MAStage: Int, CaseIterable {
    case raw, adopt, agent, review, resolve, post, readopt, snippet, preSubmit
}
private enum MAMark { case START, SAME, CHANGED, SKIP, UNOBSERVED }
private struct MATrace {
    private var prior: String?
    private var next = 0
    private(set) var marks = Array(repeating: MAMark.UNOBSERVED, count: MAStage.allCases.count)
    private mutating func put(_ stage: MAStage, _ mark: MAMark) throws {
        try verifyMA(stage.rawValue == next)
        marks[next] = mark
        next += 1
    }
    mutating func sample(_ stage: MAStage, _ text: String) throws {
        let mark: MAMark
        if let prior { mark = text.utf8.elementsEqual(prior.utf8) ? .SAME : .CHANGED }
        else { mark = .START }
        try put(stage, mark)
        prior = text
    }
    mutating func skip(_ stage: MAStage) throws { try put(stage, .SKIP) }
    mutating func lost(_ stage: MAStage) throws {
        try put(stage, .UNOBSERVED)
        prior = nil // never bridge a blind spot
    }
    mutating func end() { prior = nil; next = marks.count }
}

private func symbol(_ n: UInt32) -> String { String(Unicode.Scalar(n)!) }
private func syntheticPCM(_ n: Int) -> Data {
    var pcm = Data(capacity: n)
    for i in 0..<(n / 2) {
        let value = UInt16(truncatingIfNeeded: (i * 67) % 65_521)
        pcm.append(UInt8(truncatingIfNeeded: value))
        pcm.append(UInt8(truncatingIfNeeded: value >> 8))
    }
    return pcm
}

// Neither backend is instantiated. Exercise their distinct real completion states
// and the real LocalTranscribing interface, not a common string-returning closure.
@MainActor private final class MALocal: LocalTranscribing {
    let backend: MABackend
    let replay: Bool
    private var injected: String
    private var state = LocalRecognitionState()
    private var received = Data()
    var transcript: String { state.transcript }
    var onUpdate: ((RecognitionPreview) -> Void)?
    var requiresSpeechAuthorization: Bool { backend == .legacy }

    init(_ backend: MABackend, replay: Bool, raw: String) {
        self.backend = backend
        self.replay = replay
        injected = raw
    }
    func start() async throws {
        try verifyMA(state.beginAuthorization())
        try verifyMA(state.beginRecognition())
    }
    func appendPCM16(_ data: Data) throws {
        try verifyMA(!replay && state.acceptsAudio && data.count.isMultiple(of: 2))
        received.append(data)
    }
    func appendRecoveryPCM(_ data: Data, range: Range<Int>) async throws {
        try verifyMA(replay && state.acceptsAudio && !range.isEmpty)
        try verifyMA(range.lowerBound == received.count && range.count.isMultiple(of: 2))
        try verifyMA(range.upperBound == min(range.lowerBound + 3_200, data.count))
        received.append(data.subdata(in: range))
    }
    func matches(_ input: Data) -> Bool { received == input }
    func endAudioAndAwaitFinal() async throws -> String {
        try verifyMA(state.endAudio())
        switch backend {
        case .legacy:
            try verifyMA(state.receive(injected, isFinal: true))
        case .analyzer:
            try verifyMA(state.receiveSegment(injected, finalized: true))
            let first: LocalRecognitionState.AnalyzerCompletion = replay ? .resultsEnded : .finalizeSucceeded
            let last: LocalRecognitionState.AnalyzerCompletion = replay ? .finalizeSucceeded : .resultsEnded
            try verifyMA(!state.analyzerFinished(first))
            try verifyMA(state.analyzerFinished(last))
        }
        try verifyMA(state.isFinal && transcript.utf8.elementsEqual(injected.utf8))
        try verifyMA(!state.receive(symbol(0x2605), isFinal: true))
        try verifyMA(!state.receiveSegment(symbol(0x2605), finalized: true))
        try verifyMA(!state.analyzerFinished(.resultsEnded))
        try verifyMA(transcript.utf8.elementsEqual(injected.utf8))
        guard !transcript.isEmpty else { throw AppleLocalTranscriber.LocalError.empty(nil) }
        return transcript
    }
    func cancel() {
        state.cancel()
        state = LocalRecognitionState()
        received = Data()
        injected = ""
        onUpdate = nil
    }
}

@MainActor private final class MALocalQueue {
    private var values: [MALocal]
    init(_ values: [MALocal]) { self.values = values }
    func next() -> LocalTranscribing { values.removeFirst() }
}

@MainActor struct ModeAInjectionTests {
    private func makeTake(_ cloud: MACloud, agent: Bool = false) -> DictationTake {
        DictationTake(preferred: cloud.mode, style: agent ? .agent : .verbatim,
            japaneseHint: false, vocabulary: [], shouldPaste: true,
            options: .init(textContextCheckEnabled: true),
            snippets: [SnippetRule(trigger: symbol(0x2606), template: symbol(0x3042) + symbol(0x3044))])
    }

    // Use the product's send/finish decision and backup. The private retryLocally
    // loop is mirrored only up to the in-memory local double; no ASR permission query.
    private func inject(_ route: MARoute, cloud: MACloud, take: DictationTake,
                        local: MALocal, pcm: Data) async throws -> String {
        try verifyMA((route == .primaryLocal) == (cloud == .none))
        try verifyMA(!pcm.isEmpty && local.replay == route.replay)
        if route.replay {
            take.effectiveMode = cloud.mode
            take.local = local
        }
        let (stream, output) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(480))
        let split = min(pcm.count, 1_600)
        output.yield(pcm.subdata(in: 0..<split))
        func drain() {
            take.stoppingAt = Date()
            for start in stride(from: split, to: pcm.count, by: 64_000) {
                let end = min(start + 64_000, pcm.count)
                output.yield(pcm.subdata(in: start..<end))
            }
            take.captureDrainedCleanly = true
            output.finish()
        }
        defer { output.finish() }
        if route != .replayAfterSend { drain() }
        if !route.replay {
            for await chunk in stream {
                take.audioBackup.append(chunk)
                try local.appendPCM16(chunk)
            }
            try verifyMA(take.audioIntegrity.droppedChunks == 0 && take.audioBackup == pcm)
            let raw = try await local.endAudioAndAwaitFinal()
            take.successfulEngine = .local
            return raw
        }

        var sends = 0, finishes = 0, rescues = 0
        let raw = try await take.transcribeLive(stream, cloudEngine: cloud.mode,
            send: { _ in
                sends += 1
                if route == .replayAfterSend {
                    drain() // tail arrives while the first network write is failing
                    throw VoiceController.AppError.connectionLost
                }
            }, finish: {
                finishes += 1
                throw VoiceController.AppError.connectionLost
            }, rescue: {
                rescues += 1
                try verifyMA(!take.finished && !take.audioBackup.isEmpty && take.audioBackup == pcm)
                take.fellBackToApple = true
                try await local.start()
                let size = take.audioBackup.count
                for start in stride(from: 0, to: size, by: 3_200) {
                    let end = min(start + 3_200, size)
                    try await local.appendRecoveryPCM(take.audioBackup, range: start..<end)
                }
                return try await local.endAudioAndAwaitFinal()
            })
        try verifyMA(rescues == 1 && finishes == (route == .replayAfterSend ? 0 : 1))
        try verifyMA(sends == (route == .replayAfterSend ? 1 : 1 + (pcm.count - split + 63_999) / 64_000))
        return raw
    }

    private func evidence(_ kind: AudioActivityEvidence.Classification, pcm: Data) -> AudioActivityEvidence {
        var meter = AudioActivityMeter()
        if kind == .unavailable { return meter.evidence }
        let samples: [Float] = stride(from: 0, to: pcm.count, by: 2).map { i in
            let bits = UInt16(pcm[i]) | (UInt16(pcm[i + 1]) << 8)
            return Float(Int16(bitPattern: bits)) / 32_768
        }
        samples.withUnsafeBufferPointer { meter.observe($0) }
        if kind != .activity { return meter.evidence }
        var speech = SpeechVerification()
        speech.started()
        speech.observe(confidence: 0.9, start: 0, duration: 0.1)
        speech.complete()
        return meter.evidence.withSpeechVerification(speech)
    }

    // Only synthetic non-command dictation. No private controller resolve(),
    // recording callbacks or PostGate. The last observable is the mock request.
    private func runCase(_ route: MARoute, _ cloud: MACloud, _ backend: MABackend,
                         kind: AudioActivityEvidence.Classification, agent: Bool = false,
                         suppressed: Bool = false) async throws -> [MAMark] {
        let take = makeTake(cloud, agent: agent)
        take.automaticDeliverySuppressed = suppressed
        let content = agent
            ? [0x3042, 0x3002, 0x6b21, 0x306b, 0x3044].map { symbol(UInt32($0)) }.joined()
            : symbol(0x3042) + symbol(32) + symbol(0x3044)
        let pcm = kind == .nearSilence ? Data(count: 6_402) : syntheticPCM(6_402)
        let local = MALocal(backend, replay: route.replay, raw: content)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var environment = VoiceController.PreparationEnvironment()
        environment.loadKeyForUse = { _ in nil }
        environment.makeLocalTranscriber = { _ in local }
        let controller = VoiceController(preparation: environment, storageDirectory: root)
        var trace = MATrace()
        var queue = OrderedResultBuffer<String>()
        defer {
            try? FileManager.default.removeItem(at: root)
            trace.end()
            queue.reset()
            take.finished = true
            take.releaseResources()
            local.cancel()
        }
        try verifyMA(queue.begin(take.id))
        if !route.replay {
            let mode = try await controller.prepareRecognizer(take)
            try verifyMA(mode == .local && take.effectiveMode == .local)
            try verifyMA(take.local === local && take.appleAttempted)
            try verifyMA(take.fellBackToApple == (route == .prepareLocal))
            try verifyMA(take.usedMode == RecognitionMode.local.label)
        }
        let raw = try await inject(route, cloud: cloud, take: take, local: local, pcm: pcm)
        try verifyMA(local.matches(pcm) && raw.utf8.elementsEqual(content.utf8))
        try verifyMA(take.transcriptSource == (route == .primaryLocal ? .onDevice : .onDeviceRescue))
        try trace.sample(.raw, raw)
        take.acousticEvidence = evidence(kind, pcm: pcm)
        try verifyMA(take.acousticEvidence.classification == kind)
        take.acousticReviewRequired = AudioActivityPolicy.requiresReview(take.acousticEvidence,
            transcriptSource: take.transcriptSource, hasTranscript: true)
        let mustHold = kind == .nearSilence || kind == .unavailable ||
            (kind == .uncertain && route == .primaryLocal)
        try verifyMA(take.acousticReviewRequired == mustHold)
        let adopted = take.adoptFinalText(raw)
        try trace.sample(.adopt, adopted)
        var original = adopted
        if take.preferred == .gemini && take.style == .agent {
            original = AgentInstructionFormatting.format(adopted)
            try trace.sample(.agent, original)
        } else { try trace.skip(.agent) }

        let review = DictationReviewSession(originalText: original, engine: .local,
            options: take.options, stoppedAt: take.stoppingAt, audio: take.audioBackup,
            vocabulary: [], style: take.style, japaneseHint: false)
        take.reviewSession = review
        var rechecks = 0
        let output = await review.run { rechecks += 1 }
        try verifyMA(rechecks == 0 && review.record?.status == .incomplete)
        try trace.sample(.review, output)
        var resolved = take.adoptFinalText(output)
        try trace.sample(.resolve, resolved)
        func blocked() -> Bool {
            DictationDelivery.skipped(suppressed: take.automaticDeliverySuppressed,
                requiresReview: take.review?.status == .needsReview,
                acousticReviewRequired: take.acousticReviewRequired,
                shouldPaste: take.shouldPaste) != nil
        }
        let skip = !queue.pending.contains(take.id) || blocked()
        try verifyMA(skip == (mustHold || suppressed))
        if PostProcessingPolicy.shouldApply(mode: .tidy, enabled: true, style: take.style,
            isTransform: false, skipped: skip, noInput: false) {
            let change = PostProcessingPolicy.adoption(original: resolved, processed: symbol(0x2606))
            try verifyMA(change.rejection == nil)
            try trace.sample(.post, change.text)
            resolved = take.adoptFinalText(change.text)
            try trace.sample(.readopt, resolved)
        } else {
            try trace.skip(.post)
            try trace.skip(.readopt)
        }
        if !skip {
            var reads = 0
            let next = SnippetExpander.expansion(resolved, rules: take.snippets,
                date: Date(timeIntervalSince1970: 0)) { reads += 1; return nil }
            try verifyMA(!next.budgetExhausted && reads == 0)
            resolved = next.text
            try trace.sample(.snippet, resolved)
            if !agent { try verifyMA(resolved.utf8.elementsEqual(adopted.utf8)) }
        } else { try trace.skip(.snippet) }

        take.finished = true
        try verifyMA(queue.finish(take.id, result: resolved))
        try verifyMA(!queue.finish(take.id, result: raw))
        var requests = 0
        for (owner, candidate) in queue.drain() {
            try verifyMA(owner == take.id)
            if blocked() { try trace.skip(.preSubmit) }
            else {
                requests += 1
                try trace.sample(.preSubmit, candidate)
            }
        }
        try verifyMA(!queue.finish(take.id, result: raw) && queue.drain().isEmpty)
        try verifyMA(requests == (mustHold || suppressed ? 0 : 1))
        return trace.marks
    }

    @Test func routeCloudBackendAndHoldMatrix() async throws {
        // transcribeLive calls an existing opt-in diagnostic. Do not mutate global
        // preferences or run this fixture in a diagnostic-enabled environment.
        try verifyMA(!DiagnosticLog.isEnabled)
        var combinations = 0
        for route in MARoute.allCases {
            for cloud in MACloud.allCases where (route == .primaryLocal) == (cloud == .none) {
                for backend in MABackend.allCases {
                    combinations += 1
                    for classification: AudioActivityEvidence.Classification in
                        [.activity, .uncertain, .unavailable, .nearSilence] {
                        let observed = try await runCase(route, cloud, backend, kind: classification)
                        let release = classification == .activity ||
                            (classification == .uncertain && route != .primaryLocal)
                        let expected: [MAMark] = release
                            ? [.START, .CHANGED, .SKIP, .SAME, .SAME, .CHANGED, .SAME, .CHANGED, .SAME]
                            : [.START, .CHANGED, .SKIP, .SAME, .SAME, .SKIP, .SKIP, .SKIP, .SKIP]
                        try verifyMA(observed == expected)
                    }
                    let suppressed = try await runCase(route, cloud, backend, kind: .activity, suppressed: true)
                    try verifyMA(suppressed.suffix(4).allSatisfy { $0 == .SKIP })
                }
            }
        }
        try verifyMA(combinations == 14)
        let agent = try await runCase(.prepareLocal, .gemini, .analyzer, kind: .activity, agent: true)
        try verifyMA(agent == [.START, .SAME, .CHANGED, .SAME, .SAME, .SKIP, .SKIP, .SAME, .SAME])
    }

    @Test func bytesBlindSpotsAndChangeAtEachBoundary() throws {
        let a = symbol(0xe9), b = symbol(101) + symbol(0x301)
        try verifyMA(a == b)
        for boundary in MAStage.allCases.dropFirst() {
            var trace = MATrace()
            defer { trace.end() }
            for stage in MAStage.allCases {
                try trace.sample(stage, stage.rawValue < boundary.rawValue ? a : b)
            }
            try verifyMA(trace.marks.firstIndex(of: .CHANGED) == boundary.rawValue)
            try verifyMA(trace.marks.filter { $0 == .CHANGED }.count == 1)
        }
        var trace = MATrace()
        defer { trace.end() }
        try trace.sample(.raw, a)
        try trace.sample(.adopt, b)
        try trace.skip(.agent)
        try trace.sample(.review, a)
        try trace.lost(.resolve)
        try trace.sample(.post, a)
        try verifyMA(trace.marks == [.START, .CHANGED, .SKIP, .CHANGED, .UNOBSERVED,
                                    .START, .UNOBSERVED, .UNOBSERVED, .UNOBSERVED])
        var rejected = false
        do { try trace.sample(.post, a) } catch is MAStop { rejected = true }
        try verifyMA(rejected)
    }

    @Test func sealedBranchComparedSeparately() async throws {
        let context = TakeStreamingContext(postProcessEligible: true) { _ in (symbol(0x2606), true) }
        defer { context.cancel() }
        func compare(_ lhs: String, _ rhs: String) -> MAMark {
            lhs.utf8.elementsEqual(rhs.utf8) ? .SAME : .CHANGED
        }
        let raw = symbol(0x3042) + symbol(0x3044)
        let sealed = await context.seal(finalText: raw) { _ in }
        try verifyMA(!sealed.degraded && sealed.appliedSentences == 1)
        try verifyMA(compare(raw, sealed.rawText) == .SAME)
        try verifyMA(compare(sealed.rawText, sealed.processedText) == .CHANGED)
    }

    @Test func oldAttemptWhileNextTakeIsSpeakingAndLateCallbacks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let earlier = makeTake(.gemini), later = makeTake(.none)
        let old = MALocal(.analyzer, replay: false, raw: symbol(0x2605))
        let fresh = MALocal(.legacy, replay: false, raw: symbol(0x2606))
        let next = MALocal(.analyzer, replay: false, raw: symbol(0x25cb))
        let sources = MALocalQueue([old, fresh, next])
        var environment = VoiceController.PreparationEnvironment()
        environment.loadKeyForUse = { _ in nil }
        environment.makeLocalTranscriber = { _ in sources.next() }
        let controller = VoiceController(preparation: environment, storageDirectory: root)
        var queue = OrderedResultBuffer<String>()
        defer {
            try? FileManager.default.removeItem(at: root)
            queue.reset()
            earlier.releaseResources()
            later.releaseResources()
            old.cancel()
            fresh.cancel()
            next.cancel()
        }
        try verifyMA(queue.begin(earlier.id))
        let firstMode = try await controller.prepareRecognizer(earlier)
        try verifyMA(firstMode == .local && earlier.local === old && earlier.fellBackToApple)
        let oldCallback = old.onUpdate
        old.cancel()
        let freshMode = try await controller.prepareRecognizer(earlier)
        try verifyMA(freshMode == .local && earlier.local === fresh && earlier.fellBackToApple)
        let finalCallback = fresh.onUpdate
        try fresh.appendPCM16(syntheticPCM(3_202))
        try verifyMA(queue.begin(later.id))
        let nextMode = try await controller.prepareRecognizer(later)
        try verifyMA(nextMode == .local && later.local === next && !later.fellBackToApple)
        try next.appendPCM16(syntheticPCM(3_200))
        // Earlier has not finalized, next is accepting PCM; interleave callbacks
        // deterministically rather than relying on timeout sleeps.
        try verifyMA(oldCallback != nil && finalCallback != nil && next.onUpdate != nil)
        next.onUpdate?(RecognitionPreview(volatileTail: symbol(0x25cb)))
        oldCallback?(RecognitionPreview(finalizedPrefix: symbol(0x2605)))
        try verifyMA(earlier.partialText.isEmpty && later.partialText == symbol(0x25cb))
        finalCallback?(RecognitionPreview(volatileTail: symbol(0x2606)))
        try verifyMA(earlier.partialText == symbol(0x2606))
        try next.appendPCM16(syntheticPCM(1_600))
        let second = try await next.endAudioAndAwaitFinal()
        later.finished = true
        try verifyMA(queue.finish(later.id, result: second))
        try verifyMA(queue.drain().isEmpty)
        let first = try await fresh.endAudioAndAwaitFinal()
        earlier.finished = true
        try verifyMA(queue.finish(earlier.id, result: first))
        finalCallback?(RecognitionPreview(finalizedPrefix: symbol(0x2605)))
        try verifyMA(earlier.partialText == symbol(0x2606) && later.partialText == symbol(0x25cb))
        let ready = queue.drain()
        try verifyMA(ready.count == 2)
        try verifyMA(ready[0].0 == earlier.id && ready[0].1 == symbol(0x2606))
        try verifyMA(ready[1].0 == later.id && ready[1].1 == symbol(0x25cb))
        try verifyMA(!queue.finish(earlier.id, result: second) && queue.drain().isEmpty)
    }

    @Test func fullQueueDrainAndStopAreIndependent() async throws {
        try verifyMA(!DiagnosticLog.isEnabled)
        for cloud: MACloud in [.gemini, .amiVoice] {
            for (frames, drained, stopped) in [(479, true, true), (480, true, true),
                                              (481, true, true), (480, false, true), (480, true, false)] {
                let take = makeTake(cloud)
                defer { take.finished = true; take.releaseResources() }
                let (stream, output) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(480))
                let pcm = syntheticPCM(1_600 * frames)
                for start in stride(from: 0, to: pcm.count, by: 1_600) {
                    let chunk = pcm.subdata(in: start..<(start + 1_600))
                    switch output.yield(chunk) {
                    case .enqueued: break
                    case .dropped: take.audioIntegrity.markDropped()
                    default: throw MAStop(line: #line)
                    }
                }
                output.finish()
                guard case .terminated = output.yield(Data()) else { throw MAStop(line: #line) }
                take.stoppingAt = stopped ? Date() : nil
                take.captureDrainedCleanly = drained
                let permitted = frames <= 480 && drained && stopped
                var rescues = 0, finishes = 0
                do {
                    _ = try await take.transcribeLive(stream, cloudEngine: cloud.mode,
                        send: { _ in throw VoiceController.AppError.connectionLost },
                        finish: { finishes += 1; throw VoiceController.AppError.connectionLost },
                        rescue: {
                            rescues += 1
                            try verifyMA(take.audioBackup == pcm)
                            return symbol(0x2606)
                        })
                    try verifyMA(permitted)
                } catch VoiceController.AppError.audioDropped {
                    try verifyMA(!permitted)
                }
                try verifyMA(take.audioIntegrity.droppedChunks == max(0, frames - 480))
                try verifyMA(rescues == (permitted ? 1 : 0) && finishes == 0)
            }
        }
    }

    @Test func emptyWhitespaceAndUncertainTranscriptBoundaries() async throws {
        try verifyMA(!DiagnosticLog.isEnabled)
        let whitespace = symbol(32) + symbol(10) + symbol(9)
        for backend in MABackend.allCases {
            let empty = MALocal(backend, replay: false, raw: "")
            defer { empty.cancel() }
            try await empty.start()
            var rejectedEmpty = false
            do {
                _ = try await empty.endAudioAndAwaitFinal()
            } catch AppleLocalTranscriber.LocalError.empty {
                rejectedEmpty = true
            }
            try verifyMA(rejectedEmpty)

            let local = MALocal(backend, replay: false, raw: whitespace)
            defer { local.cancel() }
            try await local.start()
            let result = try await local.endAudioAndAwaitFinal()
            try verifyMA(result == whitespace)
            var rejectedWhitespace = false
            do {
                try VoiceController.validateFinalTranscript(result)
            } catch AppleLocalTranscriber.LocalError.empty {
                rejectedWhitespace = true
            }
            try verifyMA(rejectedWhitespace)
        }

        let uncertain = evidence(.uncertain, pcm: syntheticPCM(6_402))
        try verifyMA(uncertain.classification == .uncertain)
        let hasTranscript = !whitespace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        try verifyMA(!hasTranscript)
        try verifyMA(AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .cloud,
                                                        hasTranscript: hasTranscript))
        try verifyMA(AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .onDeviceRescue,
                                                        hasTranscript: hasTranscript))
        try verifyMA(!AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .cloud,
                                                         hasTranscript: true))
        try verifyMA(!AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .onDeviceRescue,
                                                         hasTranscript: true))
    }

    @Test func transcribeLiveCancellationAndFinishedFailureBoundaries() async throws {
        try verifyMA(!DiagnosticLog.isEnabled)
        enum Boundary {
            case finishedSend
            case finishedFinish
            case cancelledSend
            case cancelledFinish
            case finishedDuringConsumption
            case cancelledDuringConsumption
        }

        for boundary: Boundary in [
            .finishedSend,
            .finishedFinish,
            .cancelledSend,
            .cancelledFinish,
            .finishedDuringConsumption,
            .cancelledDuringConsumption
        ] {
            let take = makeTake(.gemini)
            let (stream, output) = AsyncStream<Data>.makeStream()
            output.yield(syntheticPCM(1_600))
            switch boundary {
            case .finishedDuringConsumption, .cancelledDuringConsumption:
                output.yield(syntheticPCM(1_600))
            case .finishedSend, .finishedFinish, .cancelledSend, .cancelledFinish:
                break
            }
            output.finish()

            take.captureDrainedCleanly = true
            take.stoppingAt = Date()

            let (cancelled, rescues) = await Task { @MainActor () -> (Bool, Int) in
                var rescues = 0
                do {
                    _ = try await take.transcribeLive(
                        stream,
                        cloudEngine: .gemini,
                        send: { _ in
                            switch boundary {
                            case .finishedSend:
                                take.finished = true
                                throw VoiceController.AppError.connectionLost
                            case .cancelledSend:
                                withUnsafeCurrentTask { $0?.cancel() }
                                throw VoiceController.AppError.connectionLost
                            case .finishedDuringConsumption:
                                take.finished = true
                            case .cancelledDuringConsumption:
                                withUnsafeCurrentTask { $0?.cancel() }
                            case .finishedFinish, .cancelledFinish:
                                break
                            }
                        },
                        finish: {
                            switch boundary {
                            case .finishedFinish:
                                take.finished = true
                            case .cancelledFinish:
                                withUnsafeCurrentTask { $0?.cancel() }
                            case .finishedSend, .cancelledSend, .finishedDuringConsumption, .cancelledDuringConsumption:
                                break
                            }
                            throw VoiceController.AppError.connectionLost
                        },
                        rescue: {
                            rescues += 1
                            return symbol(0x2606)
                        }
                    )
                    return (false, rescues)
                } catch is CancellationError {
                    return (true, rescues)
                } catch {
                    return (false, rescues)
                }
            }.value

            try verifyMA(cancelled && rescues == 0 && take.successfulEngine == nil)
            take.finished = true
            take.releaseResources()
        }
    }

    // Characterization of V2.1 boundaries. No device, external service, real
    // transcript, persistent store or live clipboard. No value-bearing failures.
    @Test func admissionOriginIsNotAlwaysCaptureOrigin() throws {
        var proof = SpeechVerification()
        proof.started()
        let pcm = syntheticPCM(96_000)
        var gate = SpeechAdmissionBuffer()
        try verifyMA(gate.append(pcm, proof: proof) == nil)
        proof.observe(confidence: 0.9, start: 2, duration: 0.5)
        proof.complete()
        let tail = gate.finish(proof: proof, isDigitalSilence: false)
        try verifyMA(tail == pcm.subdata(in: 32_000..<96_000))
        try verifyMA(gate.openGeometry?.releasedFrom == 1 && !gate.overflowed)
        try verifyMA(gate.finish(proof: proof, isDigitalSilence: false) == nil)
        var failed = SpeechVerification()
        failed.started()
        failed.timeOut()
        for silent in [true, false] {
            var pending = SpeechAdmissionBuffer()
            let input = silent ? Data(count: 3_200) : syntheticPCM(3_200)
            try verifyMA(pending.append(input, proof: failed) == nil)
            let final = pending.finish(proof: failed, isDigitalSilence: silent)
            if silent { try verifyMA(final == nil) }
            else { try verifyMA(final == input && !pending.opened) }
        }
    }

    @Test func outOfOrderTimestampIsNotTheInterruptionCounter() throws {
        let gate = MicrophoneStartupGate()
        gate.observeConvertedBuffer(frames: 320, at: 0)
        gate.observeConvertedBuffer(frames: 320, at: 0.2)
        try verifyMA(gate.commit(at: 0.2, deadline: 1, engineRunning: true))
        guard let token = gate.captureTokenForTap(tapGeneration: 1) else { throw MAStop(line: #line) }
        let epoch = token.stabilityEpoch
        try verifyMA(gate.observeConvertedBuffer(frames: 320, at: 0.4, epoch: epoch) == .committed)
        // Deliberately reverse the two callback timestamps, not a claim about the OS.
        try verifyMA(gate.observeConvertedBuffer(frames: 320, at: 0.3, epoch: epoch) == .dropped)
        try verifyMA(!gate.recordingWasInterrupted)
        try verifyMA(gate.invalidate(.buffersInterrupted))
        try verifyMA(gate.recordingWasInterrupted)
    }

    @Test func replayLimitBindsToAdmittedPCMNotCaptureGeometry() async throws {
        try verifyMA(!DiagnosticLog.isEnabled)
        for cloud in [MACloud.gemini, .amiVoice] {
            for route in [MARoute.replayAfterSend, .replayAfterFinish] {
                for delta in [-2, 0, 2] {
                    let take = makeTake(cloud)
                    defer { take.finished = true; take.releaseResources() }
                    let limit = DictationTake.maximumRescueBytes
                    let captured = syntheticPCM(limit + 32_000 + delta)
                    var speech = SpeechVerification()
                    speech.started()
                    speech.observe(confidence: 0.9, start: 2, duration: 0.5)
                    var gate = SpeechAdmissionBuffer()
                    guard let admitted = gate.append(captured, proof: speech) else {
                        throw MAStop(line: #line)
                    }
                    try verifyMA(admitted.count == limit + delta)
                    let (stream, output) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(480))
                    for start in stride(from: 0, to: admitted.count, by: 64_000) {
                        output.yield(admitted.subdata(in: start..<min(start + 64_000, admitted.count)))
                    }
                    take.stoppingAt = Date()
                    take.captureDrainedCleanly = true
                    output.finish()
                    var sends = 0, endings = 0, attempts = 0, over = false
                    let expected = symbol(0x25B3)
                    do {
                        let value = try await take.transcribeLive(stream, cloudEngine: cloud.mode,
                            send: { _ in
                                sends += 1
                                if route == .replayAfterSend && sends == 2 {
                                    throw VoiceController.AppError.connectionLost
                                }
                            }, finish: {
                                endings += 1
                                throw VoiceController.AppError.connectionLost
                            }, rescue: {
                                attempts += 1
                                try verifyMA(take.audioBackup == admitted)
                                return expected
                            })
                        try verifyMA(value == expected && take.successfulEngine == .local)
                    } catch VoiceController.AppError.localRecoveryTooLong {
                        over = true
                    }
                    try verifyMA(over == (delta > 0))
                    try verifyMA(attempts == (over ? 0 : 1))
                    try verifyMA(endings == (route == .replayAfterSend ? 0 : 1))
                    try verifyMA(take.audioBackup == admitted)
                }
            }
        }
    }

    @Test func analyzerSegmentAssumptionVersusLegacyReplacement() throws {
        let first = symbol(0x25A0), second = symbol(0x25B2)
        var legacy = LocalRecognitionState()
        try verifyMA(legacy.beginAuthorization() && legacy.beginRecognition())
        try verifyMA(legacy.receive(first, isFinal: false))
        try verifyMA(legacy.endAudio() && legacy.receive(first + second, isFinal: true))
        try verifyMA(legacy.transcript == first + second)
        for cumulative in [false, true] {
            var analyzer = LocalRecognitionState()
            try verifyMA(analyzer.beginAuthorization() && analyzer.beginRecognition())
            try verifyMA(analyzer.receiveSegment(first, finalized: true))
            try verifyMA(analyzer.endAudio())
            try verifyMA(analyzer.receiveSegment(cumulative ? first + second : second, finalized: true))
            try verifyMA(!analyzer.analyzerFinished(.resultsEnded))
            try verifyMA(analyzer.analyzerFinished(.finalizeSucceeded))
            try verifyMA(analyzer.transcript == (cumulative ? first + first + second : first + second))
        }
    }

    @Test func priorPrefixVersusLocalSealAndEqualSizeSubstitution() async throws {
        let left = symbol(0x25A0), right = symbol(0x25B2), period = symbol(0x3002)
        for conflict in [false, true] {
            let stream = TakeStreamingContext(postProcessEligible: true) { original in
                let chosen = PostProcessingPolicy.adoption(original: original, processed: right + period)
                return (chosen.text, chosen.rejection == nil)
            }
            defer { stream.cancel() }
            let incoming = left + period
            let local = conflict ? symbol(0x25CE) + period : incoming
            stream.ingest(finalizedPrefix: incoming)
            var fallback: String?
            let sealed = await stream.seal(finalText: local) { fallback = $0 }
            try verifyMA(sealed.rawText == local && sealed.degraded == conflict)
            if conflict {
                try verifyMA(sealed.processedText == local && fallback == nil)
            } else {
                try verifyMA(sealed.processedText == right + period && fallback == local)
            }
        }
    }

    @Test func snippetCascadeCanChangeUnchangedRawWithoutLiveClipboard() throws {
        let a = symbol(0x25A0), b = symbol(0x25B2), c = symbol(0x25CE)
        let eligible = PostProcessingPolicy.shouldApply(mode: .tidy, enabled: true, style: .verbatim,
            isTransform: false, skipped: false, noInput: false)
        let swap = PostProcessingPolicy.adoption(original: a, processed: b)
        try verifyMA(eligible && swap.rejection == nil && swap.text == b)
        let chain = [SnippetRule(trigger: a, template: b),
                     SnippetRule(trigger: b, template: "{{CLIPBOARD}}")]
        var reads = 0
        let expanded = SnippetExpander.expansion(a + a, rules: chain, date: Date(timeIntervalSince1970: 0)) {
            reads += 1
            return c
        }
        try verifyMA(!expanded.budgetExhausted && reads == 1 && expanded.text == c + c)
        let formatted = c + symbol(10) + a
        try verifyMA(UnicodeTypingPlan.safeText(formatted) == c + symbol(32) + a)
    }
}
#endif
