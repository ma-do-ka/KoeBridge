import Foundation
import Testing
@testable import KoeBridgeCore

struct SettingsNavigationTests {
    @Test func sidebarCoversEveryPageInClearGroups() {
        #expect(SettingsSection.allCases.map(\.title) == ["一般", "音声入力", "AI・Gemini", "AmiVoice", "ショートカット", "アプリ別", "履歴とデータ", "権限", "KoeBridgeについて", "ベンチ録音"])
        #expect(SettingsSection.voice.group == "基本")
        #expect(SettingsSection.amivoice.group == "基本")
        #expect(SettingsSection.permissions.group == "データと安全")
        #expect(SettingsSection.about.group == "サポート")
        #expect(SettingsSection.bench.group == "開発ツール")
        #expect(SettingsSection.allCases.allSatisfy { !$0.title.isEmpty && !$0.symbol.isEmpty })
    }

    @Test func searchRoutesToActualSettings() {
        #expect(SettingsSearchCatalog.find("日本語ヒント").first?.section == .gemini)
        #expect(SettingsSearchCatalog.find("F8").first?.section == .shortcuts)
        #expect(SettingsSearchCatalog.find("トークン").first?.section == .history)
        #expect(SettingsSearchCatalog.find("マイク").contains { $0.section == .permissions })
        #expect(SettingsSearchCatalog.find("アップデート").contains { $0.section == .about && $0.id == "updates" })
        #expect(SettingsSearchCatalog.find("自動入力").contains { $0.section == .voice })
        #expect(SettingsSearchCatalog.find("専門用語の補助").contains { $0.section == .gemini && $0.id == "vocabulary-assistance" })
        #expect(SettingsSearchCatalog.find("開発 IT").contains { $0.section == .gemini && $0.id == "vocabulary-assistance" })
        #expect(SettingsSearchCatalog.find("Mac内の句読点整理").contains { $0.section == .gemini && $0.id == "context-check" })
        #expect(SettingsSearchCatalog.find("音声 照合").contains { $0.section == .gemini && $0.id == "context-check" })
        #expect(SettingsSearchCatalog.find("AmiVoice APIキー").contains { $0.section == .amivoice && $0.id == "amivoice-apikey" })
        #expect(SettingsSearchCatalog.find("AmiVoice エンジン").contains { $0.section == .amivoice && $0.id == "amivoice-engine" })
        #expect(SettingsSearchCatalog.find("AmiVoice nolog").contains { $0.section == .amivoice && $0.id == "amivoice-privacy" })
        #expect(SettingsSearchCatalog.find("AmiVoice 自動同期").contains { $0.section == .amivoice && $0.id == "amivoice-vocabulary-sync" })
        #expect(SettingsSearchCatalog.find("用語管理").contains { $0.section == .amivoice && $0.id == "amivoice-vocabulary-management" })
        #expect(SettingsSearchCatalog.find("AmiVoice").contains { $0.section == .voice && $0.id == "engine" })
        #expect(SettingsSearchCatalog.find("AmiVoice").contains { $0.section == .history && $0.id == "usage" })
        #expect(SettingsSearchCatalog.find("入力証拠 最小化").contains { $0.section == .history && $0.id == "protected-apps" })
        #expect(SettingsSearchCatalog.find("診断カウンタ").contains { $0.section == .history && $0.id == "local-diagnostics" })
        #expect(SettingsSearchCatalog.find("ベンチ録音", developerToolsUnlocked: true).contains { $0.section == .bench && $0.id == "bench-recording" })
        #expect(SettingsSearchCatalog.find("録音", developerToolsUnlocked: true).contains { $0.section == .bench && $0.id == "bench-recording" })
        #expect(SettingsSearchCatalog.find("ベンチマーク", developerToolsUnlocked: true).contains { $0.section == .bench && $0.id == "bench-recording" })
        #expect(SettingsSearchCatalog.find("ベンチ録音").isEmpty)
        #expect(SettingsSearchCatalog.find("  ").isEmpty)
        #expect(SettingsSearchCatalog.find("never_present_keyword_123").isEmpty)
    }

    @Test func everyCatalogEntryResolvesToAnAnchorOnItsOwningPage() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        // Explicit composition graph, independently audited against SettingsView.
        let files: [SettingsSection: [String]] = [
            .general: ["SettingsGeneralPage.swift"],
            .voice: ["SettingsVoicePage.swift", "MicrophoneSettingsRow.swift"],
            .gemini: ["SettingsGeminiPage.swift", "SettingsTransformPresets.swift"],
            .amivoice: ["SettingsAmiVoicePage.swift"],
            .shortcuts: ["SettingsShortcutsPage.swift", "SettingsInputControls.swift"],
            .profiles: ["SettingsView.swift"],
            .history: ["SettingsPrivacyPage.swift", "UsageMonitorView.swift"],
            .permissions: ["SettingsPermissionsPage.swift"],
            .about: ["SettingsSupportPages.swift"],
            .bench: ["SettingsBenchRecordingPage.swift"]
        ]
        let pattern = try NSRegularExpression(pattern: #"\.settingsTarget\("([^"]+)"\)"#)
        var anchors: [SettingsSection: Set<String>] = [:]
        for (page, names) in files {
            for name in names {
                let source = try String(contentsOf: root.appendingPathComponent("Sources/KoeBridge/" + name), encoding: .utf8)
                for match in pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                    let range = try #require(Range(match.range(at: 1), in: source))
                    anchors[page, default: []].insert(String(source[range]))
                }
            }
        }
        #expect(Set(SettingsSearchCatalog.entries.map(\.id)).count == SettingsSearchCatalog.entries.count)
        for entry in SettingsSearchCatalog.entries {
            #expect(anchors[entry.section, default: []].contains(entry.id), "Missing anchor: \(entry.id) on \(entry.section)")
        }
        #expect(!SettingsSearchCatalog.find("モード").contains { $0.section == .profiles })
        #expect(SettingsSearchCatalog.find("context selection").map(\.id) == ["context-selection"])
    }

    @Test func everyCatalogEntryResolvesToAControlFocusReceiver() throws {
        func removingComments(from source: String) -> String {
            var result = ""
            var index = source.startIndex
            var inString = false
            var inLineComment = false
            var inBlockComment = false

            while index < source.endIndex {
                let character = source[index]
                let next = source.index(after: index)

                if inLineComment {
                    if character == "\n" {
                        inLineComment = false
                        result.append(character)
                    }
                    index = next
                    continue
                }

                if inBlockComment {
                    if character == "*", next < source.endIndex, source[next] == "/" {
                        inBlockComment = false
                        index = source.index(after: next)
                    } else {
                        if character == "\n" {
                            result.append(character)
                        }
                        index = next
                    }
                    continue
                }

                if inString {
                    result.append(character)
                    if character == "\\", next < source.endIndex {
                        result.append(source[next])
                        index = source.index(after: next)
                    } else {
                        if character == "\"" {
                            inString = false
                        }
                        index = next
                    }
                    continue
                }

                if character == "/", next < source.endIndex, source[next] == "/" {
                    inLineComment = true
                    index = source.index(after: next)
                } else if character == "/", next < source.endIndex, source[next] == "*" {
                    inBlockComment = true
                    index = source.index(after: next)
                } else {
                    result.append(character)
                    if character == "\"" {
                        inString = true
                    }
                    index = next
                }
            }

            return result
        }

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let sourceRoot = root.appendingPathComponent("Sources/KoeBridge")
        let enumerator = try #require(FileManager.default.enumerator(
            at: sourceRoot,
            includingPropertiesForKeys: nil
        ))
        let focusCallPattern = try NSRegularExpression(
            pattern: #"\.settingsControlFocus\([ \t]*([^)\n]*)\)"#
        )
        let literalPattern = try NSRegularExpression(pattern: #""([^"]+)""#)
        let focusIDForwardingPattern = try NSRegularExpression(
            pattern: #"\.settingsControlFocus\([ \t]*focusID[ \t]*\)"#
        )
        let focusIDLiteralPattern = try NSRegularExpression(
            pattern: #"\bfocusID[ \t]*:[ \t]*"([^"]+)"#
        )
        var focusedIDs = Set<String>()

        for case let file as URL in enumerator where file.pathExtension == "swift" {
            let source = removingComments(from: try String(contentsOf: file, encoding: .utf8))
            let sourceRange = NSRange(source.startIndex..., in: source)

            for call in focusCallPattern.matches(in: source, range: sourceRange) {
                let arguments = try #require(Range(call.range(at: 1), in: source))
                let argumentSource = String(source[arguments])
                let argumentRange = NSRange(argumentSource.startIndex..., in: argumentSource)

                for literal in literalPattern.matches(in: argumentSource, range: argumentRange) {
                    let id = try #require(Range(literal.range(at: 1), in: argumentSource))
                    focusedIDs.insert(String(argumentSource[id]))
                }
            }

            guard !focusIDForwardingPattern.matches(in: source, range: sourceRange).isEmpty else {
                continue
            }

            for literal in focusIDLiteralPattern.matches(in: source, range: sourceRange) {
                let id = try #require(Range(literal.range(at: 1), in: source))
                focusedIDs.insert(String(source[id]))
            }
        }

        for entry in SettingsSearchCatalog.entries {
            #expect(focusedIDs.contains(entry.id), "Missing control focus receiver: \(entry.id)")
        }
    }

    @Test func updateCenterHasExactlyOneRealDestination() {
        let destinations = SettingsSearchCatalog.entries.filter { $0.id == "updates" }
        #expect(destinations.count == 1)
        #expect(destinations.first?.section == .about)
        #expect(destinations.first?.title == "アップデート")
    }

    @Test func backForwardTruncatesFutureAfterNewChoice() {
        var nav = SettingsNavigation()
        #expect(nav.selected == .voice)
        nav.select(.gemini)
        nav.select(.history)
        nav.back()
        #expect(nav.selected == .gemini)
        #expect(nav.canGoForward)
        nav.select(.permissions)
        #expect(nav.selected == .permissions)
        #expect(!nav.canGoForward)
        nav.back()
        #expect(nav.selected == .gemini)
        nav.forward()
        #expect(nav.selected == .permissions)
    }

    @Test func relockingWhileViewingBenchDropsForwardHistory() {
        var nav = SettingsNavigation()
        nav.select(.bench)
        #expect(nav.selected == .bench)
        #expect(nav.canGoBack)

        nav.pruneUnavailable({ $0.isAvailable(developerToolsUnlocked: false) }, fallback: .voice)

        #expect(nav.selected == .voice)
        #expect(!nav.pages.contains(.bench))
        #expect(!nav.canGoForward)
        nav.forward()
        #expect(nav.selected == .voice)
    }

    @Test func relockingOnAnotherPageDropsBenchFromBackHistory() {
        var nav = SettingsNavigation()
        nav.select(.bench)
        nav.select(.about)
        #expect(nav.selected == .about)

        nav.pruneUnavailable({ $0.isAvailable(developerToolsUnlocked: false) }, fallback: .voice)

        #expect(nav.selected == .about)
        #expect(nav.pages == [.voice, .about])
        #expect(nav.canGoBack)
        nav.back()
        #expect(nav.selected == .voice)
        #expect(!nav.pages.contains(.bench))
    }

    @Test func repeatedPageDoesNotAddDuplicateNavigation() {
        var nav = SettingsNavigation()
        nav.select(.voice)
        #expect(nav.pages.count == 1)
        for _ in 0..<200 {
            nav.select(.gemini)
            nav.select(.voice)
        }
        #expect(nav.pages.count <= 40)
        #expect(nav.index < nav.pages.count)
    }

    @Test func repeatedSearchAndUpdateRequestsStillProduceScrollEvents() throws {
        for id in ["words", "updates"] {
            let entry = try #require(SettingsSearchCatalog.entries.first { $0.id == id })
            var nav = SettingsNavigation()
            nav.focus(entry)
            let first = try #require(nav.focusRequest)
            let originalPages = nav.pages

            // The anchor is unchanged, but a new user action must still scroll.
            nav.focus(entry)
            let second = try #require(nav.focusRequest)
            #expect(first != second)
            #expect(first.id == second.id)
            #expect(second.section == nav.selected)
            #expect(nav.pages == originalPages)
        }
    }

    @Test func pageNavigationClearsOldSearchRequests() throws {
        let entry = try #require(SettingsSearchCatalog.entries.first { $0.id == "updates" })
        var nav = SettingsNavigation()
        nav.focus(entry)
        nav.select(.about)
        #expect(nav.focusRequest == nil)
        #expect(nav.pages == [.voice, .about])

        nav.focus(entry)
        nav.back()
        #expect(nav.selected == .voice)
        #expect(nav.focusRequest == nil)
        nav.forward()
        #expect(nav.selected == .about)
        #expect(nav.focusRequest == nil)

        nav.focus(entry)
        nav.select(.permissions)
        #expect(nav.selected == .permissions)
        #expect(nav.focusRequest == nil)
    }
}
