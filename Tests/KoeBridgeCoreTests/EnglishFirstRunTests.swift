import Testing
@testable import KoeBridgeCore

struct EnglishFirstRunTests {
    @Test func guideUsesTheActualOwningPages() throws {
        let pages: [SettingsSection] = [.voice, .permissions, .gemini, .amivoice,
                                        .permissions, .permissions, .shortcuts, .history]
        #expect(EnglishFirstRun.items.count == pages.count)
        #expect(Set(EnglishFirstRun.items.map(\.id)).count == pages.count)
        for (item, section) in zip(EnglishFirstRun.items, pages) {
            let destination = try #require(item.destination)
            #expect(destination.section == section)
            #expect(!item.title.isEmpty && !item.explanation.isEmpty)
            var navigation = SettingsNavigation()
            navigation.focus(destination)
            #expect(navigation.focusRequest?.id == item.id)
        }
    }

    @Test func missingOrHiddenDestinationIsNeverOpened() {
        for key in ["", "bench-recording", "Microphone", "ｍｉｃ"] {
            let item = EnglishFirstRun.Item(id: key, title: "Fixture", explanation: "Fixture")
            #expect(item.destination == nil)
        }
    }
}
