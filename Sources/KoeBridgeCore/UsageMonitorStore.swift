import Foundation

/// Keeps pending samples visible across read and write failures until the next save.
public struct UsageMonitorStore {
    public private(set) var engineEvents: [EngineUsageSample] = []
    public private(set) var tokenEvents: [GeminiTokenSample] = []
    public private(set) var problem = ""
    private let fileURL: URL
    private var archive: UsageMonitorArchive?
    private var unsavedEngines: [EngineUsageSample] = []
    private var unsavedTokens: [GeminiTokenSample] = []

    public init(fileURL: URL = UsageMonitorArchive.defaultFileURL) {
        self.fileURL = fileURL
        do {
            let stored = try UsageMonitorArchive(fileURL: fileURL)
            archive = stored
            engineEvents = stored.engineEvents
            tokenEvents = stored.tokenEvents
        } catch {
            problem = "利用統計を読み込めません。元のデータは保持しています：\(Self.errorMessage(for: error))"
        }
    }

    public mutating func append(engineEvents: [EngineUsageSample], tokenEvents: [GeminiTokenSample],
                                now: Date = Date()) {
        let engineEvents = engineEvents.filter(\.hasValidDuration)
        let tokenEvents = tokenEvents.filter(\.hasValidCounters)
        let hasPending = !unsavedEngines.isEmpty || !unsavedTokens.isEmpty
        guard hasPending || !engineEvents.isEmpty || !tokenEvents.isEmpty else { return }

        // A previous write may have reached disk before setting permissions failed.
        // Reconcile against the actual file before retrying either kind of failure.
        // A failed first save can still have no file. A failed read needs a readable original.
        if archive == nil || (hasPending && FileManager.default.fileExists(atPath: fileURL.path)) {
            do {
                archive = try UsageMonitorArchive(forAppendingTo: fileURL, now: now)
            } catch {
                archive = nil
                problem = "利用統計を読み込めません。元のデータは保持しています：\(Self.errorMessage(for: error))"
            }
        }
        unsavedEngines = Self.retained(unsavedEngines + engineEvents, excluding: archive?.engineEvents ?? [],
                                      at: { $0.at }, maximum: UsageMonitorArchive.maximumEngineEvents, now: now)
        unsavedTokens = Self.retained(unsavedTokens + tokenEvents, excluding: archive?.tokenEvents ?? [],
                                     at: { $0.at }, maximum: UsageMonitorArchive.maximumTokenEvents, now: now)
        guard var store = archive else {
            // A failed retry may follow a write failure with previously visible saved rows.
            self.engineEvents = Self.retained(self.engineEvents + engineEvents, at: { $0.at },
                                             maximum: UsageMonitorArchive.maximumEngineEvents, now: now)
            self.tokenEvents = Self.retained(self.tokenEvents + tokenEvents, at: { $0.at },
                                            maximum: UsageMonitorArchive.maximumTokenEvents, now: now)
            return
        }
        do {
            try store.append(engineEvents: unsavedEngines, tokenEvents: unsavedTokens, now: now)
            archive = store
            self.engineEvents = store.engineEvents
            self.tokenEvents = store.tokenEvents
            unsavedEngines = []
            unsavedTokens = []
            problem = ""
        } catch {
            problem = "利用統計を保存できません。元のファイルは保持しています：\(Self.errorMessage(for: error))"
            self.engineEvents = Self.retained(store.engineEvents + unsavedEngines, at: { $0.at },
                                             maximum: UsageMonitorArchive.maximumEngineEvents, now: now)
            self.tokenEvents = Self.retained(store.tokenEvents + unsavedTokens, at: { $0.at },
                                            maximum: UsageMonitorArchive.maximumTokenEvents, now: now)
        }
    }

    public mutating func deleteAll() {
        guard var store = archive else {
            problem = "統計ファイルを読み込めないため、既存ファイルを安全に削除できません"
            return
        }
        do {
            try store.deleteAll()
            archive = store
            engineEvents = []
            tokenEvents = []
            unsavedEngines = []
            unsavedTokens = []
            problem = ""
        } catch {
            problem = "利用統計を削除できません：\(Self.errorMessage(for: error))"
        }
    }

    private static func errorMessage(for error: Error) -> String {
        (error as? UsageMonitorArchive.ArchiveError)?.errorDescription
            ?? UserFacingErrorMessage.message(for: error, operation: "利用状況")
    }

    private static func retained<T: Identifiable>(_ samples: [T], excluding saved: [T] = [],
                                                  at: (T) -> Date, maximum: Int, now: Date) -> [T] {
        let cutoff = now.addingTimeInterval(-Double(UsageMonitorArchive.retentionDays) * 86_400)
        let latest = now.addingTimeInterval(60)
        var seen = Set(saved.map(\.id))
        return Array(samples.filter {
            at($0) >= cutoff && at($0) <= latest && seen.insert($0.id).inserted
        }.sorted { at($0) < at($1) }.suffix(maximum))
    }
}
