#if os(macOS)
import Foundation
import Testing
import KoeBridgeCore
@testable import KoeBridge

@MainActor struct AppleVocabularyTests {
    // Keep fixture text and vocabulary out of failure diagnostics.
    private struct Mismatch: Error { let line: Int }
    private func verify(_ condition: Bool, line: Int = #line) throws {
        if !condition { throw Mismatch(line: line) }
    }

    private func take(_ registered: [String] = [], pairs: [(String, String)] = [],
                      profile: [String] = [], enabled: Bool = true, topic: Bool = false,
                      engine: RecognitionMode? = .local, snippets: [SnippetRule] = []) -> DictationTake {
        let learned = pairs.map { LearnedTerm(term: $1, originalFragment: $0) }
        let options = TranscriptionOptions(registeredVocabularyEnabled: enabled, topicVocabularyEnabled: topic)
        let terms = AgentVocabulary.terms(user: registered, learned: learned.map(\.term),
            registeredEnabled: enabled, topicEnabled: topic)
        let take = DictationTake(preferred: .local, style: .verbatim, japaneseHint: true,
            vocabulary: AppProfileResolver.mergedVocabulary(profileTerms: profile, globalTerms: terms),
            shouldPaste: true, options: options, snippets: snippets,
            localVocabulary: .init(registered: profile + registered, learned: learned))
        take.successfulEngine = engine
        take.recordSession = { _ in }
        return take
    }

    @Test func longestExactPairWinsWithoutChaining() throws {
        let take = take(pairs: [("仮入力", "仮出力"), ("仮入力中", "確定済み"), ("仮出力", "再変換")])
        try verify(take.adoptFinalText("🔊仮入力中と仮入力") == "🔊確定済みと仮出力")
    }

    @Test func shortAndConflictingFragmentsStayLiteral() throws {
        for targets in [["赤信号", "青信号"], ["青信号", "赤信号"]] {
            let take = take(pairs: [(" 仮名 ", "長文字"), ("仮入力", targets[0]), ("仮入力", targets[1])])
            try verify(take.adoptFinalText(" 仮名 ・仮入力") == " 仮名 ・仮入力")
            try verify(take.review == nil)
        }
        let collision = take(pairs: [("さくら", "サクラ"), ("さくら", "花吹雪")])
        try verify(collision.adoptFinalText("さくら") == "さくら" && collision.review == nil)
    }

    @Test func protectedSpansKeepTheirBytes() throws {
        let take = take(["AbcDef", "サクラ"], pairs: [("仮入力", "仮出力")])
        let block = "~~~\n仮入力 abcdef さくら\n~~~\n`仮入力` 「さくら」 https://example.org/abcdef abcdef.txt"
        try verify(take.adoptFinalText(block + "\n仮入力 abcdef さくら") == block + "\n仮出力 AbcDef サクラ")
    }

    @Test func asciiVariantsRequireLetterBoundaries() throws {
        let take = take(["MSFT", "AB", "Foo-Bar"])
        try verify(take.adoptFinalText("前ms ft、Ms-Ft、MSFT、ab、foobar、foo bar、xmsft、msftx") ==
            "前MSFT、MSFT、MSFT、ab、Foo-Bar、Foo-Bar、xmsft、msftx")
    }

    @Test func profileAndLearnedSpellingsExcludeTopicDefaults() throws {
        let take = take(pairs: [("置換候補", "LaSer")], profile: ["FooBar"], topic: true)
        try verify(take.adoptFinalText("laser foo bar github えむしーぴー") == "LaSer FooBar github えむしーぴー")
        let explicit = self.take(["GitHub"], topic: true)
        try verify(explicit.adoptFinalText("github") == "GitHub")
    }

    @Test func uniqueKanaAndAcronymReadings() throws {
        let take = take(["サクラ", "MCP"], pairs: [("旧表現", "シグナル")])
        try verify(take.adoptFinalText("さくら、しぐなる、えむしーぴー。") == "サクラ、シグナル、MCP。")
    }

    @Test func shortCollidingOrCorrectReadingsAreUntouched() throws {
        let take = take(["サクラ", "さくら", "キャク", "ミライ", "ABC", "エービーシー"])
        try verify(take.adoptFinalText("サくら、きゃく、ミライ、えーびーしー") == "サくら、きゃく、ミライ、えーびーしー")
        try verify(take.review == nil)
    }

    @Test func disabledAndNonLocalResultsSkipCorrection() throws {
        for engine in [RecognitionMode.gemini, .amivoice, nil] {
            let take = take(["AbcDef"], pairs: [("仮入力", "仮出力")], engine: engine)
            try verify(take.adoptFinalText("仮入力 abcdef") == "仮入力 abcdef")
            try verify(take.review == nil)
        }
        let disabled = take(["AbcDef"], pairs: [("仮入力", "仮出力")], enabled: false, topic: true)
        try verify(disabled.adoptFinalText("仮入力 abcdef github") == "仮入力 abcdef github")
    }

    @Test func commandTransformAndFixSkipAllAdoption() throws {
        for index in 0...2 {
            let take = take(["AbcDef", "サクラ"], pairs: [("仮入力", "仮出力")])
            switch index {
            case 0: take.commandCandidate = .newline
            case 1: take.transformSelection = "選択"
            default: take.isFixLastInput = true
            }
            let source = "前 後 仮入力 abcdef さくら"
            try verify(take.adoptFinalText(source) == source && take.review == nil)
        }
    }

    @Test func invalidLengthsRollBackWithoutNote() throws {
        for target in ["", "短", "長過ぎる置換候補文字列"] {
            let take = take(pairs: [("仮入力中", target)])
            try verify(take.adoptFinalText("仮入力中") == "仮入力中" && take.review == nil)
        }
    }

    @Test func ratioEndpointsAreInclusive() throws {
        for target in ["短縮", "長文候補確定済み"] {
            let take = take(pairs: [("仮入力中", target)])
            try verify(take.adoptFinalText("仮入力中") == target)
        }
    }

    @Test func historyNotePreservesExistingHolds() async throws {
        let take = take(["AbcDef"])
        let text = take.adoptFinalText("abcdef")
        let session = DictationReviewSession(originalText: text, engine: .local,
            options: .init(audioRecheckEnabled: true), stoppedAt: nil, audio: Data(),
            vocabulary: take.vocabulary, style: take.style, japaneseHint: true)
        take.reviewSession = session
        _ = await session.run { Issue.record("Unexpected recheck") }
        try verify(take.review?.status == .incomplete)
        try verify(take.review?.note.contains(session.record?.note ?? "") == true)
        try verify(take.review?.note.contains("補正あり") == true)
        take.acousticReviewRequired = true
        try verify(take.review?.status == .needsReview && take.review?.note.contains("補正あり") == true)
        try verify(take.review?.note.contains("AbcDef") == false)
    }

    @Test func existingSnippetTriggersArePreserved() throws {
        let take = take(["AbcDef"], snippets: [.init(trigger: "abc def", template: "展開")])
        try verify(take.adoptFinalText("abc def、abcdef") == "abc def、AbcDef")
    }

    @Test func byteBudgetRejectsOversizedOutput() throws {
        let source = String(repeating: "仮入力", count: 15_000)
        let take = take(pairs: [("仮入力", "長文候補済み")])
        try verify(take.adoptFinalText(source) == source && take.review == nil)
    }

    @Test func correctSurfaceAndLongerKanaWordsStayIntact() throws {
        let take = take(["サクラ", "さくらい", "AbcDef", "ABC-DEF"])
        try verify(take.adoptFinalText("さくらい、さくらんぼ、abcdef") == "さくらい、さくらんぼ、abcdef")
        try verify(take.review == nil)
        let compound = self.take(["東京駅", "とうきょう"])
        try verify(compound.adoptFinalText("東京駅へ行く") == "東京駅へ行く" && compound.review == nil)
    }

    @Test func phrasesAtVocabularyLimit() throws {
        let terms = (0..<99).map { "Item\($0)" } + ["AbcDef", "FooBar"]
        let take = take(terms)
        try verify(take.adoptFinalText("abcdef foobar") == "AbcDef foobar")
    }

    @Test func japaneseTokenReadingsInContext() throws {
        let take = take(["サクラ", "東京"])
        try verify(take.adoptFinalText("さくらを使う。とうきょう。") == "サクラを使う。東京。")
    }

    @Test func variantsDoNotCreateSnippetTriggers() throws {
        let take = take(["AbcDef"], snippets: [.init(trigger: "AbcDef", template: "{{CLIPBOARD}}")])
        try verify(take.adoptFinalText("abc def") == "abc def" && take.review == nil)
    }

    @Test func distinctReadingsCanCoexistWithCollisions() throws {
        let take = take(["サクラ", "さくら", "スミレ", "キャク"])
        try verify(take.adoptFinalText("サくら、すみれ、きゃく。") == "サくら、スミレ、きゃく。")
    }

    @Test func exactFragmentOutsideProtectedSpansOnly() throws {
        let take = take(pairs: [("旧入力", "新出力"), ("旧試験", "新試験")])
        try verify(take.adoptFinalText("旧入力、旧試験、旧入力。『旧入力』、旧試験/場所") ==
            "新出力、新試験、新出力。『旧入力』、旧試験/場所")
    }

    #if DEBUG
    @Test func rescuePersistsOnceThroughStreamingAndWholeTake() async throws {
        for streaming in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            var preparation = VoiceController.PreparationEnvironment()
            preparation.makeInputTrace = { _ in nil }
            preparation.recordSession = { _ in }
            let controller = VoiceController(preparation: preparation, storageDirectory: root)
            let take = take(pairs: [("仮入力", "仮出力"), ("仮出力", "再変換")], engine: nil)
            take.stoppingAt = Date()
            take.captureDrainedCleanly = true
            take.postProcessEnabled = true
            if streaming {
                take.streaming = TakeStreamingContext(postProcessEligible: true) { ($0, true) }
            }
            var meter = AudioActivityMeter()
            Array(repeating: Float(0.1), count: 4 * AudioActivityMeter.frameSamples).withUnsafeBufferPointer {
                meter.observe($0)
            }
            take.acousticEvidence = meter.evidence
            let stream = AsyncStream<CapturePacket> { $0.finish() }
            var inserted: [String] = []
            await controller.transmitForTesting(stream, take: take, pipeline: .init(id: take.id,
                finish: { throw Mismatch(line: #line) }, rescue: { "仮入力。" },
                review: { $0 }, process: { $0 }, insert: { inserted.append($0) }))
            try verify(take.successfulEngine == .local && inserted == ["仮出力。"])
            try verify(controller.history.first?.text == inserted.first)
            try verify(controller.history.first?.review?.note.contains("補正あり") == true)
        }
    }
    #endif
}
#endif
