import Foundation
import Testing
@testable import KoeBridgeCore

struct GeminiFinalizationTests {
    @Test func interimBoundaryKeepsEveryScalarInPreview() {
        for (prefix, tail) in [("か", "\u{3099}く"), ("👩", "\u{200D}💻")] {
            var assembler = TranscriptAssembler(budget: .dictation)
            assembler.apply(.final(prefix))
            assembler.apply(.interim(tail))
            #expect(assembler.preview.volatileTail.utf8.elementsEqual(tail.utf8))
            #expect(assembler.preview.text.utf8.elementsEqual((prefix + tail).utf8))
            #expect(assembler.committedText.utf8.elementsEqual(prefix.utf8))
            assembler.apply(.final(tail))
            #expect(assembler.committedText.utf8.elementsEqual((prefix + tail).utf8))
        }
    }

    @Test func interimReplacementAndLongLegitimateFinalsRemainExact() {
        var limited = TranscriptAssembler(budget: .dictation)
        var control = TranscriptAssembler()
        for i in 0..<4096 {
            limited.apply(.interim(String(repeating: "仮", count: 100) + String(i)))
        }
        #expect(!limited.exceededFinalBudget && limited.finalCount == 0)
        for i in 0..<1024 {
            let event = TranscribeEvent.final("長い発話の区間" + String(i))
            limited.apply(event, segmentIdentity: String(i))
            control.apply(event, segmentIdentity: String(i))
        }
        #expect(!limited.exceededFinalBudget)
        #expect(limited.finalCount == 1024)
        #expect(limited.committedText.utf8.elementsEqual(control.committedText.utf8))
    }

    @Test func oversizedFirstFinalKeepsOnlyWholeScalarsForRecovery() {
        var limited = TranscriptAssembler(budget: .init(bytes: 8, identities: 4))
        limited.apply(.final("日月火水"))
        limited.apply(.interim("遅着"))
        #expect(limited.exceededFinalBudget && limited.committedText.isEmpty)
        #expect(limited.recoveryText == "日月")
    }

    private let end = ContinuousClock.now

    @Test func aFinalBeforeTheStopIsNotProofThatTheEndWasReceived() {
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(-2)),
            endAcknowledgedAt: nil, now: end.advanced(by: .seconds(6))))
    }

    @Test func anOldTurnCompleteMustNotAuthorizeTheNewStop() {
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(-3)),
            endAcknowledgedAt: end.advanced(by: .seconds(-0.5)), now: end.advanced(by: .seconds(6))))
    }

    @Test func aNewTurnCompleteCanAuthorizeAnEarlierFinal() {
        let prior = end.advanced(by: .seconds(-0.05))
        let completed = end.advanced(by: .seconds(0.2))
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: prior,
            endAcknowledgedAt: completed, now: end.advanced(by: .seconds(0.3))))
        #expect(FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: prior,
            endAcknowledgedAt: completed, now: end.advanced(by: .seconds(0.9))))
    }

    @Test func aFinalNeedsExplicitCompletion() {
        // Even a final received AFTER end may be a delayed earlier segment.
        let fresh = end.advanced(by: .seconds(0.2))
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: fresh,
            endAcknowledgedAt: nil, now: end.advanced(by: .seconds(0.8))))
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: fresh,
            endAcknowledgedAt: nil, now: end.advanced(by: .seconds(8))))
    }

    @Test func segmentFinishedDoesNotAuthorizeWholeActivity() {
        let raw = """
        {"serverContent":{"inputTranscription":{"text":"確定した前半","finished":true}}}
        """
        #expect(GeminiWire.transcriptionFinished(raw))
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(0.2)),
            endAcknowledgedAt: nil, now: end.advanced(by: .seconds(7))))
    }

    @Test func pendingInterimBlocksAutoPaste() {
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(0.1)),
            endAcknowledgedAt: end.advanced(by: .seconds(0.2)), now: end.advanced(by: .seconds(3)),
            hasPendingInterim: true, lastTranscriptionAt: end.advanced(by: .seconds(1))))
    }

    @Test(arguments: [
        #"{"finished":true}"#,
        #"{"text":"","finished":true}"#,
        #"{"text":" \t\n　","finished":true}"#
    ], [false, true])
    func emptyFinalKeepsInterimRecoverableAndBlocksAutoPasteUntilValidFinal(
        _ emptyFinal: String, _ hasPriorFinal: Bool
    ) throws {
        var assembler = TranscriptAssembler(budget: .dictation)
        assembler.beginActivity()
        var lastFinalAt: ContinuousClock.Instant?
        var lastTranscriptionAt: ContinuousClock.Instant?

        func receive(_ frame: GeminiServerFrame, at time: ContinuousClock.Instant) {
            for event in frame.events {
                let previousCount = assembler.finalCount
                assembler.apply(event, segmentIdentity: frame.finalSegmentIdentity)
                if assembler.finalCount > previousCount { lastFinalAt = time }
                lastTranscriptionAt = time
            }
        }

        // Acknowledgement and quiet time are sufficient even for a pre-stop final.
        func canFinish() -> Bool {
            FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: lastFinalAt,
                endAcknowledgedAt: end.advanced(by: .milliseconds(200)), now: end.advanced(by: .seconds(2)),
                hasPendingInterim: !assembler.interim.isEmpty, lastTranscriptionAt: lastTranscriptionAt)
        }

        let prefix = hasPriorFinal ? "前半です。" : ""
        if hasPriorFinal {
            let prior = try GeminiWire.decode(#"{"serverContent":{"inputTranscription":{"text":"前半です。","finished":true}}}"#)
            receive(prior, at: end.advanced(by: .milliseconds(-100)))
            #expect(canFinish())
        }
        let interim = try GeminiWire.decode(#"{"serverContent":{"interimInputTranscription":{"text":"後半の重要な内容です"}}}"#)
        receive(interim, at: end)
        #expect(assembler.interim == "後半の重要な内容です")

        let empty = try GeminiWire.decode(#"{"serverContent":{"inputTranscription":\#(emptyFinal)}}"#)
        #expect(empty.transcriptionFinished)
        receive(empty, at: end.advanced(by: .milliseconds(100)))

        #expect(assembler.finalCount == (hasPriorFinal ? 1 : 0))
        #expect(assembler.committedText == prefix)
        #expect(assembler.interim == "後半の重要な内容です")
        #expect(assembler.recoveryText == prefix + "後半の重要な内容です")
        #expect(!canFinish())

        let valid = try GeminiWire.decode(#"{"serverContent":{"inputTranscription":{"text":"後半の重要な内容です。","finished":true}}}"#)
        receive(valid, at: end.advanced(by: .milliseconds(300)))
        #expect(assembler.interim.isEmpty)
        #expect(assembler.finalCount == (hasPriorFinal ? 2 : 1))
        #expect(assembler.committedText == prefix + "後半の重要な内容です。")
        #expect(assembler.recoveryText == assembler.committedText)
        #expect(canFinish())
    }

    @Test func anyPreStopFinalNeedsAnAcknowledgement() {
        for age in [0.001, 0.25, 1.0, 2.0, 45.0] {
            #expect(!FinalizationPolicy.canFinish(endedAt: end,
                lastFinalAt: end.advanced(by: .seconds(-age)), endAcknowledgedAt: nil,
                now: end.advanced(by: .seconds(7))))
        }
    }

    @Test func unscopedCompletionCannotBypassTheEndWrite() {
        // endedAt is the WRITE COMPLETION barrier, not the user's stop or the
        // start of a suspended socket send. These frames arrived during it.
        let delayedFinal = end.advanced(by: .seconds(-0.02))
        let earlyCompletion = end.advanced(by: .seconds(-0.01))
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: delayedFinal,
            endAcknowledgedAt: earlyCompletion, now: end.advanced(by: .seconds(3))))
        #expect(FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: delayedFinal,
            endAcknowledgedAt: end.advanced(by: .seconds(0.1)), now: end.advanced(by: .seconds(0.8))))
    }

    @Test func manualEndAcceptsFastCompletionOnlyAfterSuccessfulWrite() {
        var endpoint = TimedManualEndpointState<ContinuousClock.Instant>()
        endpoint.beginEnd() // All queued PCM has already been written.
        endpoint.receiveTurnComplete(at: end.advanced(by: .seconds(-0.1)))
        #expect(endpoint.phase == .writingEnd)
        #expect(endpoint.acknowledgedEndAt == nil)
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(-0.05)),
            endAcknowledgedAt: endpoint.acknowledgedEndAt, now: end.advanced(by: .seconds(0.8))))
        // The socket send succeeds after the receive task handled its reply.
        endpoint.endWriteSucceeded(at: end)
        #expect(endpoint.writeCompletedAt == end)
        #expect(endpoint.acknowledgedEndAt == end)
        #expect(FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(-0.05)),
            endAcknowledgedAt: endpoint.acknowledgedEndAt, now: end.advanced(by: .seconds(0.8))))
    }

    @Test func manualEndIgnoresCompletionBeforeItsWriteBegins() {
        var endpoint = TimedManualEndpointState<ContinuousClock.Instant>()
        endpoint.receiveTurnComplete(at: end.advanced(by: .seconds(-0.2)))
        endpoint.beginEnd()
        endpoint.endWriteSucceeded(at: end)
        #expect(endpoint.acknowledgedEndAt == nil)
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(0.1)),
            endAcknowledgedAt: endpoint.acknowledgedEndAt, now: end.advanced(by: .seconds(0.8))))
        // A later, activity-scoped completion follows the other valid order.
        endpoint.receiveTurnComplete(at: end.advanced(by: .seconds(0.2)))
        #expect(FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(0.1)),
            endAcknowledgedAt: endpoint.acknowledgedEndAt, now: end.advanced(by: .seconds(0.8))))
    }

    @Test func failedOrCancelledEndWritesCannotAcknowledgeCompletion() {
        for cancelled in [false, true] {
            var endpoint = TimedManualEndpointState<ContinuousClock.Instant>()
            endpoint.beginEnd()
            endpoint.receiveTurnComplete(at: end.advanced(by: .seconds(-0.1)))
            if cancelled { endpoint.cancel() } else { endpoint.endWriteFailed() }
            // Late continuations and frames must not resurrect the operation.
            endpoint.endWriteSucceeded(at: end)
            endpoint.receiveTurnComplete(at: end.advanced(by: .seconds(0.1)))
            endpoint.beginEnd()
            #expect(endpoint.phase == (cancelled ? .cancelled : .failed))
            #expect(endpoint.writeCompletedAt == nil)
            #expect(endpoint.acknowledgedEndAt == nil)
            #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(0.1)),
                endAcknowledgedAt: endpoint.acknowledgedEndAt, now: end.advanced(by: .seconds(0.8))))
        }
    }

    @Test func cancellationRevokesAnAcknowledgedManualEnd() {
        var endpoint = TimedManualEndpointState<ContinuousClock.Instant>()
        endpoint.beginEnd()
        endpoint.receiveTurnComplete(at: end.advanced(by: .seconds(-0.1)))
        endpoint.endWriteSucceeded(at: end)
        #expect(endpoint.acknowledgedEndAt != nil)
        endpoint.cancel()
        endpoint.receiveTurnComplete(at: end.advanced(by: .seconds(0.1)))
        #expect(endpoint.acknowledgedEndAt == nil)
    }

    @Test func manualActivityEndFinalizesWithoutModelTurnComplete() throws {
        var endpoint = TimedManualEndpointState<ContinuousClock.Instant>()
        var assembler = TranscriptAssembler()
        assembler.beginActivity()
        endpoint.beginEnd()
        // Matches the dedicated Transcribe manual-VAD response: final text
        // plus root voiceActivity ACTIVITY_END, with no model turnComplete.
        let events = try GeminiWire.parse("""
        {"serverContent":{"inputTranscription":{"text":"3,000円です。"}},"voiceActivity":{"type":"ACTIVITY_END"}}
        """)
        for event in events {
            assembler.apply(event)
            if case .activityEnd = event {
                endpoint.receiveActivityEnd(at: end.advanced(by: .seconds(-0.05)))
            }
        }
        #expect(endpoint.acknowledgedEndAt == nil)
        endpoint.endWriteSucceeded(at: end)
        #expect(assembler.committedText == "3,000円です。")
        #expect(FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(-0.05)),
            endAcknowledgedAt: endpoint.acknowledgedEndAt, now: end.advanced(by: .seconds(0.8)),
            hasPendingInterim: !assembler.interim.isEmpty))
        // The new acknowledgement does not authorize an unfinished suffix.
        assembler.apply(.interim("ただし"))
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(-0.05)),
            endAcknowledgedAt: endpoint.acknowledgedEndAt, now: end.advanced(by: .seconds(0.8)),
            hasPendingInterim: !assembler.interim.isEmpty))
    }

    @Test func manualActivityEndNeverBypassesFailedOrUnstartedEnd() {
        var early = TimedManualEndpointState<ContinuousClock.Instant>()
        early.receiveActivityEnd(at: end.advanced(by: .seconds(-0.2)))
        early.beginEnd()
        early.endWriteSucceeded(at: end)
        #expect(early.acknowledgedEndAt == nil)
        for cancelled in [false, true] {
            var endpoint = TimedManualEndpointState<ContinuousClock.Instant>()
            endpoint.beginEnd()
            endpoint.receiveActivityEnd(at: end.advanced(by: .seconds(-0.1)))
            if cancelled { endpoint.cancel() } else { endpoint.endWriteFailed() }
            endpoint.endWriteSucceeded(at: end)
            endpoint.receiveActivityEnd(at: end.advanced(by: .seconds(0.1)))
            #expect(endpoint.acknowledgedEndAt == nil)
            #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end,
                endAcknowledgedAt: endpoint.acknowledgedEndAt, now: end.advanced(by: .seconds(0.8))))
        }
    }

    @Test func identicalInterimRemainsPendingUntilItsOwnFinal() {
        var assembler = TranscriptAssembler()
        assembler.beginActivity()
        assembler.apply(.final("こんにちは"))
        assembler.apply(.interim("こんにちは"))
        #expect(assembler.interim == "こんにちは")
        #expect(assembler.committedText == "こんにちは")
        #expect(assembler.recoveryText == "こんにちはこんにちは")
        assembler.apply(.final("こんにちは"))
        #expect(assembler.interim.isEmpty)
        #expect(assembler.committedText == "こんにちはこんにちは")
    }

    @Test func retransmittedFinalIsNotNewAcceptedFinalization() {
        var assembler = TranscriptAssembler()
        assembler.beginActivity()
        assembler.apply(.final("これが確定済み"), segmentIdentity: "0s|1s|")
        let committedCount = assembler.finalCount
        assembler.apply(.interim("後続の指示"))
        assembler.apply(.final("これが確定済み"), segmentIdentity: "0s|1s|")
        #expect(assembler.finalCount == committedCount)
        #expect(assembler.committedText == "これが確定済み")
        #expect(assembler.interim == "後続の指示")
    }

    @Test func conflictingTextForTheSameRangeRemainsRecoverable() {
        var assembler = TranscriptAssembler()
        assembler.beginActivity()
        assembler.apply(.final("30,000円です。"), segmentIdentity: "0s|1s|")
        assembler.apply(.final("3,000円です。"), segmentIdentity: "0s|1s|")
        #expect(assembler.hasConflictingFinals)
        #expect(assembler.recoveryText.contains("30,000円です。"))
        #expect(assembler.recoveryText.contains("3,000円です。"))
        #expect(assembler.finalCount == 2)
    }

    @Test func consecutiveTurnsMayLegitimatelyUseTheSameWords() {
        var assembler = TranscriptAssembler()
        assembler.beginActivity()
        assembler.apply(.final("はい"), segmentIdentity: "0s|1s|")
        assembler.apply(.turnComplete)
        assembler.apply(.final("はい"), segmentIdentity: "0s|1s|")
        #expect(assembler.committedText == "はい")
        assembler.beginActivity()
        assembler.apply(.final("はい"), segmentIdentity: "0s|1s|")
        #expect(assembler.committedText == "はいはい")
    }

    @Test func repeatedWordsWithinOneActivityArePreserved() {
        var assembler = TranscriptAssembler()
        assembler.beginActivity()
        assembler.apply(.final("はい"), segmentIdentity: "0s|1s|")
        assembler.apply(.final("はい"), segmentIdentity: "1s|2s|")
        assembler.apply(.final("はい"))
        #expect(assembler.committedText == "はいはいはい")
        #expect(assembler.finalCount == 3)
    }

    @Test func laterTranscriptionResetsTheQuietPeriod() {
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(0.7)),
            endAcknowledgedAt: end.advanced(by: .seconds(0.1)), now: end.advanced(by: .seconds(0.8)),
            lastTranscriptionAt: end.advanced(by: .seconds(0.7))))
        #expect(FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(0.7)),
            endAcknowledgedAt: end.advanced(by: .seconds(0.1)), now: end.advanced(by: .seconds(1.1)),
            lastTranscriptionAt: end.advanced(by: .seconds(0.7))))
    }

    @Test func completionAloneAndFutureEventsCannotAuthorizeInsertion() {
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: nil,
            endAcknowledgedAt: end.advanced(by: .seconds(0.1)), now: end.advanced(by: .seconds(5))))
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end.advanced(by: .seconds(2)),
            endAcknowledgedAt: end.advanced(by: .seconds(0.1)), now: end.advanced(by: .seconds(1))))
        #expect(!FinalizationPolicy.canFinish(endedAt: end, lastFinalAt: end,
            endAcknowledgedAt: end.advanced(by: .seconds(2)), now: end.advanced(by: .seconds(1))))
    }
}
