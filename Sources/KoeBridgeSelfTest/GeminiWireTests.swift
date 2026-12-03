import Foundation
import KoeBridgeCore

struct GeminiWireTests {
    func setupAndAudioMatchGoogleWireFormat() throws {
        let setup = try GeminiWire.setup(vocabulary: ["GitHub", "n8n", "GitHub"], smart: false, japaneseHint: true)
        let obj = try require(JSONSerialization.jsonObject(with: Data(setup.utf8)) as? [String: Any])
        let dict = try require(obj["setup"] as? [String: Any])
        check(dict["model"] as? String == "models/gemini-4-live")
        let generation = try require(dict["generationConfig"] as? [String: Any])
        check(generation["responseModalities"] as? [String] == ["TEXT"])
        let realtimeConfig = try require(dict["realtimeInputConfig"] as? [String: Any])
        let detection = try require(realtimeConfig["automaticActivityDetection"] as? [String: Any])
        check(detection["disabled"] as? Bool == true)
        let transcription = try require(dict["inputAudioTranscription"] as? [String: Any])
        check(transcription["languageCodes"] as? [String] == ["ja-JP"])
        check(transcription["mode"] as? String == "VERBATIM")
        check(transcription["customVocabulary"] as? [String] == ["GitHub", "n8n"])
        let audio = try GeminiWire.audio(Data([0, 1, 255]))
        let wire = try require(JSONSerialization.jsonObject(with: Data(audio.utf8)) as? [String: Any])
        let realtime = try require(wire["realtimeInput"] as? [String: Any])
        let pcm = try require(realtime["audio"] as? [String: Any])
        check(pcm["mimeType"] as? String == "audio/pcm;rate=16000")
        check(pcm["data"] as? String == "AAH/")
    }

    func parseInterimFinalTurnComplete() throws {
        let events = try GeminiWire.parse("""
        {"serverContent":{"interimInputTranscription":{"text":"おは"},"inputTranscription":{"text":"おはよう"},"turnComplete":true}}
        """)
        check(events == [.interim("おは"), .final("おはよう"), .turnComplete])
    }

    func manualActivityEndUsesRawWireType() throws {
        let raw = """
        {"voiceActivity":{"type":"ACTIVITY_END","audioOffset":"1.25s"}}
        """
        let events = try GeminiWire.parse(raw)
        check(events == [.activityEnd])
        check(GeminiWire.frameKind(raw) == "voiceActivity")
        // voiceActivityType is the SDK property, not the raw WebSocket field.
        let sdkShape = try GeminiWire.parse("""
        {"voiceActivity":{"voiceActivityType":"ACTIVITY_END"}}
        """)
        check(sdkShape.isEmpty)
    }

    func manualActivityEndCanAccompanyFinalText() throws {
        let events = try GeminiWire.parse("""
        {"serverContent":{"inputTranscription":{"text":"考えてから続けました。"}},"voiceActivity":{"type":"ACTIVITY_END"}}
        """)
        check(events == [.final("考えてから続けました。"), .activityEnd])
    }

    func unrelatedSignalsDoNotAcknowledgeManualEnd() throws {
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
            check(events.isEmpty)
        }
    }

    func setupComplete() throws {
        let events = try GeminiWire.parse("{\"setupComplete\":{}}")
        check(events == [.setupComplete])
    }

    func decodedFramePreservesAllSignalsAndMetadata() throws {
        let raw = """
        {"serverContent":{"interimInputTranscription":{"text":"途中"},"inputTranscription":{"text":"確定しました。","startOffset":"0s","endOffset":"1.25s","speakerLabel":"speaker0","finished":true},"turnComplete":true},"voiceActivity":{"type":"ACTIVITY_END"},"usageMetadata":{"promptTokenCount":12,"candidatesTokenCount":3,"totalTokenCount":15}}
        """
        let frame = try GeminiWire.decode(raw)
        check(frame.events == [.interim("途中"), .final("確定しました。"), .turnComplete, .activityEnd])
        check(frame.finalSegmentIdentity == "0s|1.25s|speaker0")
        check(frame.transcriptionFinished)
        check(frame.tokenUsage == GeminiTokenUsage(promptTokens: 12, responseTokens: 3, totalTokens: 15))
        check(frame.diagnosticKind == "voiceActivity")
        try check(try GeminiServerFrame(data: Data(raw.utf8)) == frame)
        // Existing helpers share the decoder and retain their public contract.
        try check(try GeminiWire.parse(raw) == frame.events)
        check(GeminiWire.finalSegmentIdentity(raw) == frame.finalSegmentIdentity)
        check(GeminiWire.transcriptionFinished(raw) == frame.transcriptionFinished)
        check(GeminiWire.parseTokenUsage(raw) == frame.tokenUsage)
        check(GeminiWire.frameKind(raw) == frame.diagnosticKind)
    }

    func decodedFrameRetainsUsageAndOptionalFrames() throws {
        let usage = try GeminiWire.decode("{\"usageMetadata\":{\"totalTokenCount\":0}}")
        check(usage.events.isEmpty)
        check(usage.tokenUsage?.totalTokens == 0)
        check(usage.diagnosticKind == "usageMetadata")
        let emptyFinal = try GeminiWire.decode("{\"serverContent\":{\"inputTranscription\":{\"finished\":true}}}")
        check(emptyFinal.events.isEmpty)
        check(emptyFinal.transcriptionFinished)
        check(emptyFinal.finalSegmentIdentity == nil)
        // Unknown, well-formed schema additions remain forward compatible.
        let unknown = try GeminiWire.decode("{\"futureMetadata\":{\"text\":\"PRIVATE\"}}")
        check(unknown.events.isEmpty)
        check(unknown.diagnosticKind == "other")
    }

    func malformedFrameFailsInsteadOfBecomingEmptyMessage() {
        let validPrefix = Data("{\"serverContent\":{\"inputTranscription\":{\"text\":\"前半\"}}}".utf8)
        for data in [Data([0xff]), validPrefix + Data([0xff]), Data(), Data("[]".utf8), Data("null".utf8)] {
            do {
                _ = try GeminiServerFrame(data: data)
                check(false)
            } catch {
                check(error is WireError)
            }
        }
        check(GeminiWire.finalSegmentIdentity("garbled") == nil)
        check(GeminiWire.parseTokenUsage("garbled") == nil)
        check(!GeminiWire.transcriptionFinished("garbled"))
        check(GeminiWire.frameKind("garbled") == "invalid_json")
    }

    func decodedErrorKeepsDiagnosticsContentFree() throws {
        let frame = try GeminiWire.decode("{\"error\":{\"message\":\"PRIVATE_FAILURE\"}}")
        check(frame.events == [.providerError(GeminiProviderError(code: nil))])
        check(frame.diagnosticKind == "error")
        check(frame.finalSegmentIdentity == nil)
        check(frame.tokenUsage == nil)
        check(!frame.transcriptionFinished)
    }

    func assemblerJapaneseSegmentsAndEnglish() {
        var a = TranscriptAssembler()
        a.apply(.interim("おは"))
        check(a.displayText == "おは")
        a.apply(.final("おはよう"))
        a.apply(.final("ございます"), segmentIdentity: "1s|2s|")
        a.apply(.final("ございます"), segmentIdentity: "1s|2s|")
        check(a.committedText == "おはようございます")
        a.apply(.final("GitHub"))
        a.apply(.final("API"))
        check(a.committedText == "おはようございますGitHub API")
        a.apply(.interim("を使う"))
        check(a.displayText == "おはようございますGitHub APIを使う")
    }

    func recoveryRetainsUncommittedInstructions() {
        var assembler = TranscriptAssembler()
        assembler.apply(.final("GitHubのIssueを確認する。"))
        assembler.apply(.interim("続いてテストし、PRを作成する。"))
        check(assembler.committedText == "GitHubのIssueを確認する。")
        check(assembler.recoveryText == "GitHubのIssueを確認する。続いてテストし、PRを作成する。")
        assembler.apply(.interim("続いてテストし、PRを作成する。その後は停止。"))
        check(assembler.recoveryText == "GitHubのIssueを確認する。続いてテストし、PRを作成する。その後は停止。")
        assembler.apply(.final("続いてテストし、PRを作成する。その後は停止。"))
        check(assembler.recoveryText == assembler.committedText)
        check(assembler.interim.isEmpty)
    }

    func overlappingSegmentsDoNotEraseSpokenWords() {
        var a = TranscriptAssembler()
        a.apply(.final("今日は"))
        a.apply(.final("今日は晴れ"))
        // Shared text is not a cumulative-transcript contract or a segment ID.
        check(a.committedText == "今日は今日は晴れ")
    }

    func segmentAssemblyPreservesNumbersNamesAndNegations() {
        var a = TranscriptAssembler()
        for segment in ["GitHubのPRは", "123番、金額は", "30,000円ではありません。", "3,000円です。", "マージしないでください。"] {
            a.apply(.final(segment))
        }
        check(a.committedText == "GitHubのPRは123番、金額は30,000円ではありません。3,000円です。マージしないでください。")
    }

    func finalSegmentMetadataIsOptionalAndContentFree() {
        let raw = """
        {"serverContent":{"inputTranscription":{"text":"PRIVATE","startOffset":"0s","endOffset":"1.25s","finished":true}}}
        """
        check(GeminiWire.finalSegmentIdentity(raw) == "0s|1.25s|")
        check(GeminiWire.transcriptionFinished(raw))
        let noOffsets = """
        {"serverContent":{"inputTranscription":{"text":"PRIVATE"}}}
        """
        check(GeminiWire.finalSegmentIdentity(noOffsets) == nil)
        check(!GeminiWire.transcriptionFinished(noOffsets))
        let missingEnd = """
        {"serverContent":{"inputTranscription":{"startOffset":"0s"}}}
        """
        check(GeminiWire.finalSegmentIdentity(missingEnd) == nil)
        let emptyTerminal = """
        {"serverContent":{"inputTranscription":{"finished":true}}}
        """
        check(GeminiWire.transcriptionFinished(emptyTerminal))
        check(!GeminiWire.transcriptionFinished("garbled"))
    }

    func unknownFramesCanBeDiagnosedWithoutLeakingTheirText() {
        let raw = """
        {"serverContent":{"modelTurn":{"parts":[{"text":"PRIVATE"}]}}}
        """
        check(GeminiWire.frameKind(raw) == "serverContent.other")
        check(!GeminiWire.frameKind(raw).contains("PRIVATE"))
        check(GeminiWire.frameKind("{\"goAway\":{}}") == "goAway")
    }
}
