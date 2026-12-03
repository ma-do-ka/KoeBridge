import Foundation
import Testing
@testable import KoeBridgeCore

struct GeminiWireTests {
    @Test func setupAndAudioMatchGoogleWireFormat() throws {
        let setup = try GeminiWire.setup(vocabulary: ["GitHub", "n8n", "GitHub"], smart: false, japaneseHint: true)
        let obj = try #require(JSONSerialization.jsonObject(with: Data(setup.utf8)) as? [String: Any])
        let dict = try #require(obj["setup"] as? [String: Any])
        #expect(dict["model"] as? String == "models/gemini-4-live")
        let generation = try #require(dict["generationConfig"] as? [String: Any])
        #expect(generation["responseModalities"] as? [String] == ["TEXT"])
        let realtimeConfig = try #require(dict["realtimeInputConfig"] as? [String: Any])
        let detection = try #require(realtimeConfig["automaticActivityDetection"] as? [String: Any])
        #expect(detection["disabled"] as? Bool == true)
        let transcription = try #require(dict["inputAudioTranscription"] as? [String: Any])
        #expect(transcription["languageCodes"] as? [String] == ["ja-JP"])
        #expect(transcription["mode"] as? String == "VERBATIM")
        #expect(transcription["customVocabulary"] as? [String] == ["GitHub", "n8n"])
        let audio = try GeminiWire.audio(Data([0, 1, 255]))
        let wire = try #require(JSONSerialization.jsonObject(with: Data(audio.utf8)) as? [String: Any])
        let realtime = try #require(wire["realtimeInput"] as? [String: Any])
        let pcm = try #require(realtime["audio"] as? [String: Any])
        #expect(pcm["mimeType"] as? String == "audio/pcm;rate=16000")
        #expect(pcm["data"] as? String == "AAH/")
    }

    @Test func parseInterimFinalTurnComplete() throws {
        let events = try GeminiWire.parse("""
        {"serverContent":{"interimInputTranscription":{"text":"おは"},"inputTranscription":{"text":"おはよう"},"turnComplete":true}}
        """)
        #expect(events == [.interim("おは"), .final("おはよう"), .turnComplete])
    }

    @Test func manualActivityEndUsesRawWireType() throws {
        let raw = """
        {"voiceActivity":{"type":"ACTIVITY_END","audioOffset":"1.25s"}}
        """
        let events = try GeminiWire.parse(raw)
        #expect(events == [.activityEnd])
        #expect(GeminiWire.frameKind(raw) == "voiceActivity")
        // voiceActivityType is the SDK property, not the raw WebSocket field.
        let sdkShape = try GeminiWire.parse("""
        {"voiceActivity":{"voiceActivityType":"ACTIVITY_END"}}
        """)
        #expect(sdkShape.isEmpty)
    }

    @Test func manualActivityEndCanAccompanyFinalText() throws {
        let events = try GeminiWire.parse("""
        {"serverContent":{"inputTranscription":{"text":"考えてから続けました。"}},"voiceActivity":{"type":"ACTIVITY_END"}}
        """)
        #expect(events == [.final("考えてから続けました。"), .activityEnd])
    }

    @Test func unrelatedSignalsDoNotAcknowledgeManualEnd() throws {
        for raw in [
            """
            {"voiceActivity":{"type":"ACTIVITY_START"}}
            """,
            """
            {"voiceActivity":{"type":"TYPE_UNSPECIFIED"}}
            """,
            """
            {"serverContent":{"voiceActivity":{"type":"ACTIVITY_END"},"generationComplete":true,"interactionStatus":"IDLE"}}
            """
        ] {
            let events = try GeminiWire.parse(raw)
            #expect(events.isEmpty)
        }
    }

    @Test func setupComplete() throws {
        let events = try GeminiWire.parse("{\"setupComplete\":{}}")
        #expect(events == [.setupComplete])
    }

    @Test func decodedFramePreservesAllSignalsAndMetadata() throws {
        let raw = """
        {"serverContent":{"interimInputTranscription":{"text":"途中"},"inputTranscription":{"text":"確定しました。","startOffset":"0s","endOffset":"1.25s","speakerLabel":"speaker0","finished":true},"turnComplete":true},"voiceActivity":{"type":"ACTIVITY_END"},"usageMetadata":{"promptTokenCount":12,"candidatesTokenCount":3,"totalTokenCount":15}}
        """
        let frame = try GeminiWire.decode(raw)
        #expect(frame.events == [.interim("途中"), .final("確定しました。"), .turnComplete, .activityEnd])
        #expect(frame.finalSegmentIdentity == "0s|1.25s|speaker0")
        #expect(frame.transcriptionFinished)
        #expect(frame.tokenUsage == GeminiTokenUsage(promptTokens: 12, responseTokens: 3, totalTokens: 15))
        #expect(frame.diagnosticKind == "voiceActivity")
        #expect(try GeminiServerFrame(data: Data(raw.utf8)) == frame)
        // Existing helpers share the decoder and retain their public contract.
        #expect(try GeminiWire.parse(raw) == frame.events)
        #expect(GeminiWire.finalSegmentIdentity(raw) == frame.finalSegmentIdentity)
        #expect(GeminiWire.transcriptionFinished(raw) == frame.transcriptionFinished)
        #expect(GeminiWire.parseTokenUsage(raw) == frame.tokenUsage)
        #expect(GeminiWire.frameKind(raw) == frame.diagnosticKind)
    }

    @Test func decodedFrameRetainsUsageAndOptionalFrames() throws {
        let usage = try GeminiWire.decode("{\"usageMetadata\":{\"totalTokenCount\":0}}")
        #expect(usage.events.isEmpty)
        #expect(usage.tokenUsage?.totalTokens == 0)
        #expect(usage.diagnosticKind == "usageMetadata")
        let emptyFinal = try GeminiWire.decode("{\"serverContent\":{\"inputTranscription\":{\"finished\":true}}}")
        #expect(emptyFinal.events.isEmpty)
        #expect(emptyFinal.transcriptionFinished)
        #expect(emptyFinal.finalSegmentIdentity == nil)
        // Unknown, well-formed schema additions remain forward compatible.
        let unknown = try GeminiWire.decode("{\"futureMetadata\":{\"text\":\"PRIVATE\"}}")
        #expect(unknown.events.isEmpty)
        #expect(unknown.diagnosticKind == "other")
    }

    @Test func malformedFrameFailsInsteadOfBecomingEmptyMessage() {
        let validPrefix = Data("{\"serverContent\":{\"inputTranscription\":{\"text\":\"前半\"}}}".utf8)
        for data in [Data([0xff]), validPrefix + Data([0xff]), Data(), Data("[]".utf8), Data("null".utf8)] {
            #expect(throws: WireError.self) { try GeminiServerFrame(data: data) }
        }
        #expect(GeminiWire.finalSegmentIdentity("garbled") == nil)
        #expect(GeminiWire.parseTokenUsage("garbled") == nil)
        #expect(!GeminiWire.transcriptionFinished("garbled"))
        #expect(GeminiWire.frameKind("garbled") == "invalid_json")
    }

    @Test func decodedErrorKeepsDiagnosticsContentFree() throws {
        let frame = try GeminiWire.decode("{\"error\":{\"message\":\"PRIVATE_FAILURE\"}}")
        #expect(frame.events == [.providerError(GeminiProviderError(code: nil))])
        #expect(frame.diagnosticKind == "error")
        #expect(frame.finalSegmentIdentity == nil)
        #expect(frame.tokenUsage == nil)
        #expect(!frame.transcriptionFinished)
    }

    @Test func assemblerJapaneseSegmentsAndEnglish() {
        var a = TranscriptAssembler()
        a.apply(.interim("おは"))
        #expect(a.displayText == "おは")
        a.apply(.final("おはよう"))
        a.apply(.final("ございます"), segmentIdentity: "1s|2s|")
        a.apply(.final("ございます"), segmentIdentity: "1s|2s|")
        #expect(a.committedText == "おはようございます")
        a.apply(.final("GitHub"))
        a.apply(.final("API"))
        #expect(a.committedText == "おはようございますGitHub API")
        a.apply(.interim("を使う"))
        #expect(a.displayText == "おはようございますGitHub APIを使う")
    }

    @Test func recoveryRetainsUncommittedInstructionsWithoutAutotypingThem() {
        var assembler = TranscriptAssembler()
        assembler.apply(.final("GitHubのIssueを確認する。"))
        assembler.apply(.interim("続いてテストし、PRを作成する。"))
        #expect(assembler.committedText == "GitHubのIssueを確認する。")
        #expect(assembler.recoveryText == "GitHubのIssueを確認する。続いてテストし、PRを作成する。")
        assembler.apply(.interim("続いてテストし、PRを作成する。その後は停止。"))
        #expect(assembler.recoveryText == "GitHubのIssueを確認する。続いてテストし、PRを作成する。その後は停止。")
        assembler.apply(.final("続いてテストし、PRを作成する。その後は停止。"))
        #expect(assembler.recoveryText == assembler.committedText)
        #expect(assembler.interim.isEmpty)
    }

    @Test func overlappingSegmentsDoNotEraseSpokenWords() {
        var a = TranscriptAssembler()
        a.apply(.final("今日は"))
        a.apply(.final("今日は晴れ"))
        // Shared text is not a cumulative-transcript contract or a segment ID.
        #expect(a.committedText == "今日は今日は晴れ")
    }

    @Test func segmentAssemblyPreservesNumbersNamesAndNegations() {
        var a = TranscriptAssembler()
        for segment in ["GitHubのPRは", "123番、金額は", "30,000円ではありません。", "3,000円です。", "マージしないでください。"] {
            a.apply(.final(segment))
        }
        #expect(a.committedText == "GitHubのPRは123番、金額は30,000円ではありません。3,000円です。マージしないでください。")
    }

    @Test func finalSegmentMetadataIsOptionalAndContentFree() {
        let raw = """
        {"serverContent":{"inputTranscription":{"text":"PRIVATE","startOffset":"0s","endOffset":"1.25s","finished":true}}}
        """
        #expect(GeminiWire.finalSegmentIdentity(raw) == "0s|1.25s|")
        #expect(GeminiWire.transcriptionFinished(raw))
        let noOffsets = """
        {"serverContent":{"inputTranscription":{"text":"PRIVATE"}}}
        """
        #expect(GeminiWire.finalSegmentIdentity(noOffsets) == nil)
        #expect(!GeminiWire.transcriptionFinished(noOffsets))
        let missingEnd = """
        {"serverContent":{"inputTranscription":{"startOffset":"0s"}}}
        """
        #expect(GeminiWire.finalSegmentIdentity(missingEnd) == nil)
        let emptyTerminal = """
        {"serverContent":{"inputTranscription":{"finished":true}}}
        """
        #expect(GeminiWire.transcriptionFinished(emptyTerminal))
        #expect(!GeminiWire.transcriptionFinished("garbled"))
    }

    @Test func diagnosticFrameKindOmitsContent() {
        let raw = """
        {"serverContent":{"modelTurn":{"parts":[{"text":"PRIVATE"}]}}}
        """
        #expect(GeminiWire.frameKind(raw) == "serverContent.other")
        #expect(!GeminiWire.frameKind(raw).contains("PRIVATE"))
        #expect(GeminiWire.frameKind("{\"goAway\":{}}") == "goAway")
    }
}
