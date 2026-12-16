import Testing
@testable import KoeBridgeCore

struct RecentlyOpenedSettingsTests {
    @Test func stateIsWindowLocalAndBounded() {
        var recent = RecentlyOpenedSettings()
        #expect(recent.entries.isEmpty)
        for id in ["general", "engine", "words", "autopaste", "apikey", "words"] {
            recent.remember(id)
        }
        #expect(recent.entries.map(\.id) == ["words", "apikey", "autopaste", "engine"])
        #expect(RecentlyOpenedSettings().entries.isEmpty)
        recent.clear()
        #expect(recent.entries.isEmpty)
    }

    @Test func arbitraryTextAndHiddenRoutesAreNotRemembered() {
        var recent = RecentlyOpenedSettings()
        for id in ["", " general", "Engine", "マイク", "bench-recording", "ｇｅｎｅｒａｌ", "words/../general"] {
            recent.remember(id)
        }
        #expect(recent.entries.isEmpty)
        for entry in SettingsSearchCatalog.entries {
            recent.remember(entry.id)
            #expect(!recent.entries.contains { $0.section == .bench })
            if entry.section != .bench { #expect(recent.entries.first?.id == entry.id) }
        }
    }

    @Test func reopeningResolvesRealFocusAndDoesNotRestoreQuery() throws {
        var recent = RecentlyOpenedSettings()
        var navigation = SettingsNavigation()
        recent.remember("microphone")
        let row = try #require(recent.entries.first)
        navigation.focus(row)
        let first = navigation.focusRequest
        navigation.focus(row)
        #expect(first != navigation.focusRequest)
        #expect(navigation.selected == .permissions)
        #expect(navigation.focusRequest?.id == "microphone")
        navigation.back()
        #expect(navigation.selected == .voice)
    }
}
