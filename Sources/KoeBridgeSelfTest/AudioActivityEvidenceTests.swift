import Foundation
import KoeBridgeCore

struct AudioActivityEvidenceTests {
    func preRollGeometryPreservesOnsetAndReportsActualRelease() {
        for (start, releasedFrom) in [(2.0, 1.0), (0.5, 0.0)] {
            var proof = SpeechVerification()
            proof.started()
            proof.observe(confidence: 0.95, start: start, duration: 0.5)
            var buffer = SpeechAdmissionBuffer()
            let audio = Data(repeating: 1, count: 96_000)
            check(buffer.openGeometry == nil)
            let released = buffer.append(audio, proof: proof)
            check(released == audio.subdata(in: Int(releasedFrom * 32_000)..<audio.count))
            check(buffer.openGeometry?.firstSpeechStart == start)
            check(buffer.openGeometry?.releasedFrom == releasedFrom)
            check(buffer.openGeometry?.bufferedDuration == 3.0)
            let geometry = buffer.openGeometry
            let pause = Data(repeating: 0, count: 3_200)
            check(buffer.append(pause, proof: SpeechVerification()) == pause)
            check(buffer.openGeometry == geometry)
        }
    }
    func openGeometryReportsFallbackAndFinishConfirmation() {
        var proof = SpeechVerification()
        proof.started()
        proof.observe(confidence: 0.95, start: 10, duration: 0.5)
        var buffer = SpeechAdmissionBuffer()
        let audio = Data(repeating: 2, count: 3_200)
        check(buffer.append(audio, proof: SpeechVerification()) == nil)
        check(buffer.finish(proof: proof, isDigitalSilence: false) == audio)
        check(buffer.openGeometry?.releasedFrom == 0)
        check(buffer.openGeometry?.bufferedDuration == 0.1)
        check(buffer.finish(proof: proof, isDigitalSilence: false) == nil)
    }
    func heldFeedbackExplainsHoldAndCopyAndPreservesOwnership() {
        check(OverlayFeedback.heldForReview.message.contains("保留"))
        check(OverlayFeedback.heldForReview.message.contains("コピー"))
        let id = UUID()
        check(OverlayFeedback.mayUpdate(owner: id, resolved: id, newRecordingActive: false))
        check(!OverlayFeedback.mayUpdate(owner: id, resolved: id, newRecordingActive: true))
        check(!OverlayFeedback.mayUpdate(owner: UUID(), resolved: id, newRecordingActive: false))
        check(!OverlayFeedback.mayUpdate(owner: nil, resolved: id, newRecordingActive: false))
    }
    private func sample(_ samples: [Float]) -> AudioActivityEvidence {
        var meter = AudioActivityMeter()
        samples.withUnsafeBufferPointer { meter.observe($0) }
        return meter.evidence
    }
    private func modulatedTone(_ amplitude: Float) -> [Float] {
        (0..<16_000).map { index in
            guard (3_200..<10_000).contains(index) else { return 0 }
            return Float(sin(Double(index) / 9.5)) * amplitude * (0.4 + Float(index % 1_200) / 1_200)
        }
    }
    private func proof() -> SpeechVerification {
        var proof = SpeechVerification()
        proof.started(); proof.observe(confidence: 0.95, start: 0, duration: 0.5)
        return proof
    }
    func silenceCannotBeConfirmedByModelText() {
        let silence = sample(Array(repeating: 0, count: 48_000))
        check(silence.classification == .nearSilence)
        check(AudioActivityPolicy.shouldDiscardQuietTake(silence, pcmBytes: 96_000, hasTranscript: false))
        check(!AudioActivityPolicy.shouldDiscardQuietTake(silence, pcmBytes: 96_000, hasTranscript: true))
        check(AudioActivityPolicy.requiresReview(silence))
        check(!AudioActivityPolicy.mayShowInterim(silence))
        let classifierFalsePositive = silence.withSpeechVerification(proof())
        check(classifierFalsePositive.classification == .nearSilence)
        check(!AudioActivityPolicy.mayShowInterim(classifierFalsePositive))
        check(AudioActivityPolicy.requiresReview(classifierFalsePositive))
        var pending = SpeechAdmissionBuffer()
        check(pending.append(Data(repeating: 0, count: 32_000), proof: SpeechVerification()) == nil)
        check(pending.finish(proof: SpeechVerification(), isDigitalSilence: true) == nil)
    }
    func ambientNoiseAndClickRequireReview() {
        check(sample(Array(repeating: 0.005, count: 16_000)).classification == .uncertain)
        var click = Array(repeating: Float.zero, count: 16_000)
        click[100] = 0.8
        check(sample(click).classification == .uncertain)
        let fluctuating = sample(modulatedTone(0.03))
        check(fluctuating.activeFrames >= 4 && fluctuating.maximumFrameRMS >= 0.0025)
        check(fluctuating.modulation >= 0.12)
        check(AudioActivityPolicy.requiresReview(fluctuating))
        check(!AudioActivityPolicy.mayShowInterim(fluctuating))
    }
    func speechAndWhisperCanBeInput() {
        for amplitude in [Float(0.0006), 0.007, 0.018] {
            let signal = sample(modulatedTone(amplitude))
            check(signal.classification == .uncertain)
            check(signal.withSpeechVerification(proof()).classification == .activity)
        }
        var failed = proof(); failed.fail()
        check(!failed.allowsTranscript)
        var timeout = proof(); timeout.timeOut(); timeout.complete()
        check(!timeout.allowsTranscript)
    }
    func weakSpeechCannotBeThrownAway() {
        let low = sample(modulatedTone(0.0006))
        check(AudioActivityPolicy.requiresReview(low))
        check(!AudioActivityPolicy.shouldDiscardQuietTake(low, pcmBytes: 32_000, hasTranscript: false))
        var tail = Array(repeating: Float.zero, count: 3_200)
        tail.append(0.01)
        check(sample(tail).classification == .uncertain)
        var pending = SpeechAdmissionBuffer()
        let audio = Data(repeating: 1, count: 3_200)
        check(pending.append(audio, proof: SpeechVerification()) == nil)
        check(pending.finish(proof: SpeechVerification(), isDigitalSilence: false) == audio)
        check(pending.finish(proof: proof(), isDigitalSilence: false) == nil)
    }
    func cloudTranscriptCorroboratesSpeech() {
        let uncertain = sample(modulatedTone(0.03))
        check(uncertain.classification == .uncertain)
        let verified = uncertain.withSpeechVerification(proof())
        check(verified.classification == .activity)
        let silence = sample(Array(repeating: 0, count: 48_000))
        check(silence.classification == .nearSilence)
        let unavailable = sample(Array(repeating: 0.008, count: 200))
        check(unavailable.classification == .unavailable)
        // A non-empty cloud transcript is itself speech corroboration: the
        // on-device classifier's veto alone cannot hold the take.
        check(!AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .cloud, hasTranscript: true))
        check(!AudioActivityPolicy.requiresReview(verified, transcriptSource: .cloud, hasTranscript: true))
        // Exact digital silence and unusable evidence stay fail-closed.
        check(AudioActivityPolicy.requiresReview(silence, transcriptSource: .cloud, hasTranscript: true))
        check(AudioActivityPolicy.requiresReview(unavailable, transcriptSource: .cloud, hasTranscript: true))
        // Apple on-device recognition chosen as the primary engine keeps the veto.
        check(AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .onDevice, hasTranscript: true))
        check(!AudioActivityPolicy.requiresReview(verified, transcriptSource: .onDevice, hasTranscript: true))
        // On-device rescue after a cloud failure releases the .uncertain
        // hold on a non-empty transcript (owner decision 2026-12-09: the
        // alternative is losing the dictation), while an empty rescue
        // transcript still corroborates nothing.
        check(!AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .onDeviceRescue, hasTranscript: true))
        check(AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .onDeviceRescue, hasTranscript: false))
        // Exact digital silence and unusable evidence stay fail-closed
        // for rescue too.
        check(AudioActivityPolicy.requiresReview(silence, transcriptSource: .onDeviceRescue, hasTranscript: true))
        check(AudioActivityPolicy.requiresReview(unavailable, transcriptSource: .onDeviceRescue, hasTranscript: true))
        // An empty or absent transcript corroborates nothing.
        check(AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .cloud, hasTranscript: false))
        check(AudioActivityPolicy.requiresReview(uncertain, transcriptSource: .none, hasTranscript: false))
        check(AudioActivityPolicy.requiresReview(uncertain))
    }
    func invalidPCMDoesNotAuthorizeInput() {
        var signal = modulatedTone(0.02)
        signal[500] = .nan
        check(sample(signal).invalidSamples == 1)
        check(sample(signal).withSpeechVerification(proof()).classification == .uncertain)
        var observed = SpeechVerification(); observed.started()
        observed.observe(confidence: 0.7, start: 0, duration: 0.5)
        observed.observe(confidence: 0.7, start: 0, duration: 0.5)
        check(!observed.allowsTranscript)
        observed.observe(confidence: 0.7, start: 0.25, duration: 0.5)
        check(observed.allowsTranscript)
        observed.timeOut()
        observed.observe(confidence: 1, start: 1, duration: 0.5)
        check(!observed.allowsTranscript)
    }
}
