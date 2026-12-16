/// Entry points for the in-app guide. Routes resolve only through the public
/// settings catalog. No engine, key or permission is changed by the guide.
public enum EnglishFirstRun {
    public struct Item: Sendable, Identifiable {
        public let id: String
        public let title: String
        public let explanation: String
        public var destination: SettingsSearchEntry? {
            SettingsSearchCatalog.entries.first {
                $0.id == id && $0.section.isAvailable(developerToolsUnlocked: false)
            }
        }
    }

    public static let items: [Item] = [
        Item(id: "engine", title: "Choose a speech engine",
             explanation: "Apple recognizes speech on supported Macs. Gemini and AmiVoice send audio to their services and may incur charges. Review other cloud options separately."),
        Item(id: "microphone", title: "Check microphone access",
             explanation: "If denied, allow access in System Settings. Apple recognition on macOS versions before 26 also needs Speech Recognition permission."),
        Item(id: "apikey", title: "Set up Gemini",
             explanation: "Only for Gemini. Use your own API key. Registering a key does not verify billing or connectivity."),
        Item(id: "amivoice-apikey", title: "Set up AmiVoice",
             explanation: "Only for AmiVoice. Use its own key, not a Gemini key. Check your provider's billing terms first."),
        Item(id: "accessibility", title: "Check Accessibility",
             explanation: "For automatic typing, allow access to the destination first. For manual recovery, you can copy from history instead."),
        Item(id: "post", title: "Check keyboard event access",
             explanation: "If automatic typing still fails, check this separate permission and the original text field."),
        Item(id: "shortcut", title: "Review recording shortcuts",
             explanation: "Select a text field before recording. In toggle mode, press again to stop. In hold mode, release to stop."),
        Item(id: "history", title: "Recover missing text",
             explanation: "If delivery is unconfirmed or partial, check the destination first. Copy only missing text. Local history is stored as plain text.")
    ]
}
