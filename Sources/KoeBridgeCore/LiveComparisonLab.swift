import Foundation

/// An offline lab. The public entry point accepts a style and explicit intent only;
/// never a URL, provider response, secret, user's vocabulary, audio or transcript.
public enum LiveComparisonLab {
    public enum Failure: Error { case incompatibleStyle, setup, fixture }
    public struct Summary: Equatable, Sendable {
        public let model: String
        public let acceptedSegments: Int
        public let replaysIgnored: Int
        public let interimHeld: Bool
        public let silenceHeld: Bool
        public let gapSeconds: Int
    }

    static func setup(liveOne: Bool, style: TranscriptionStyle) throws -> String {
        guard !liveOne || style == .verbatim || style == .agent else { throw Failure.incompatibleStyle }
        let raw = try GeminiWire.setup(vocabulary: [], style: style, japaneseHint: true)
        guard liveOne else { return raw }
        guard var root = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              var setup = root["setup"] as? [String: Any],
              setup["model"] as? String == "models/" + GeminiWire.modelID,
              let transcription = setup["inputAudioTranscription"] as? [String: Any],
              transcription["mode"] as? String == "VERBATIM"
        else { throw Failure.setup }
        // Synthetic contract only. Not approved for a live connection or billing.
        setup["model"] = "models/gemini-transcribe-live-1"
        root["setup"] = setup
        return String(decoding: try JSONSerialization.data(withJSONObject: root, options: .sortedKeys), as: UTF8.self)
    }

    struct Probe {
        private(set) var assembler = TranscriptAssembler(budget: .dictation)
        private(set) var replays = 0
        private(set) var lastSecond: Int?
        private(set) var longestGap = 0

        mutating func receive(_ raw: String, at second: Int) throws {
            guard second >= 0, second >= (lastSecond ?? 0) else { throw Failure.fixture }
            let frame = try GeminiWire.decode(raw)
            guard !frame.announcesGoAway, !frame.events.isEmpty else { throw Failure.fixture }
            for event in frame.events {
                switch event {
                case .providerError, .error: throw Failure.fixture
                case .interim, .final:
                    let previous = assembler.finalCount
                    assembler.apply(event, segmentIdentity: frame.finalSegmentIdentity)
                    guard !assembler.hasConflictingFinals, !assembler.exceededFinalBudget else { throw Failure.fixture }
                    if case .final(let text) = event, previous == assembler.finalCount,
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        replays += 1
                    }
                case .turnComplete, .activityEnd, .setupComplete: break
                }
            }
            if let lastSecond { longestGap = max(longestGap, second - lastSecond) }
            lastSecond = second
        }
    }

    static let first = #"{"serverContent":{"inputTranscription":{"text":"A","startOffset":"0s","endOffset":"1s"}}}"#
    static let interim = #"{"serverContent":{"interimInputTranscription":{"text":"B"}}}"#
    static let later = #"{"serverContent":{"inputTranscription":{"text":"A","startOffset":"61s","endOffset":"62s"}}}"#
    static let silence = #"{"serverContent":{"turnComplete":true}}"#

    public static func run(liveOne: Bool = false, style: TranscriptionStyle) throws -> Summary {
        let raw = try setup(liveOne: liveOne, style: style)
        guard let root = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let config = root["setup"] as? [String: Any], let model = config["model"] as? String,
              let input = config["realtimeInputConfig"] as? [String: Any],
              let detection = input["automaticActivityDetection"] as? [String: Any],
              detection["disabled"] as? Bool == true else { throw Failure.setup }
        var voice = Probe()
        try voice.receive(first, at: 1)
        try voice.receive(interim, at: 2)
        try voice.receive(first, at: 2)
        let held = voice.assembler.finalCount == 1 && voice.assembler.interim == "B"
        try voice.receive(later, at: 62)
        var quiet = Probe()
        try quiet.receive(silence, at: 0)
        let silent = quiet.assembler.finalCount == 0 && quiet.assembler.displayText.isEmpty
        guard held, silent, voice.assembler.finalCount == 2, voice.replays == 1,
              voice.longestGap == 60, voice.assembler.interim.isEmpty else { throw Failure.fixture }
        return Summary(model: model, acceptedSegments: voice.assembler.finalCount,
                       replaysIgnored: voice.replays, interimHeld: held,
                       silenceHeld: silent, gapSeconds: voice.longestGap)
    }
}
