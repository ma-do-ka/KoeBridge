/// Window-scoped: retain only IDs that the local, non-developer catalog owns.
/// Never keep a query, setting value, credential, or developer-only entry.
public struct RecentlyOpenedSettings: Equatable, Sendable {
    private var ids: [String] = []
    public init() {}

    private static func lookup(_ id: String) -> SettingsSearchEntry? {
        SettingsSearchCatalog.entries.first {
            $0.id == id && $0.section.isAvailable(developerToolsUnlocked: false)
        }
    }

    public var entries: [SettingsSearchEntry] {
        ids.compactMap { Self.lookup($0) }
    }

    public mutating func remember(_ id: String) {
        guard Self.lookup(id) != nil else { return }
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
        ids = Array(ids.prefix(4))
    }

    public mutating func clear() { ids.removeAll() }
}
