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
        guard archive == nil || hasPending || !engineEvents.isEmpty || !tokenEvents.isEmpty else { return }

        // A retry can start without a file only if the first write never reached disk.
        var candidate = archive
        if archive?.hasBackingFile != true || hasPending {
            do {
                candidate = try UsageMonitorArchive(forAppendingTo: fileURL, now: now,
                                                    allowMissing: archive?.hasBackingFile == false)
            } catch {
                candidate = nil
                archive = nil
                problem = "利用統計を読み込めません。元のデータは保持しています：\(Self.errorMessage(for: error))"
            }
        }
        let engines = unsavedEngines + engineEvents
        let tokens = unsavedTokens + tokenEvents
        if var store = candidate {
            let newEngines = Self.retained(engines, excluding: store.engineEvents, at: { $0.at },
                                           maximum: UsageMonitorArchive.maximumEngineEvents, now: now)
            let newTokens = Self.retained(tokens, excluding: store.tokenEvents, at: { $0.at },
                                          maximum: UsageMonitorArchive.maximumTokenEvents, now: now)
            do {
                try store.append(engineEvents: newEngines, tokenEvents: newTokens, now: now)
                archive = store
                self.engineEvents = store.engineEvents
                self.tokenEvents = store.tokenEvents
                unsavedEngines = []
                unsavedTokens = []
                problem = ""
                return
            } catch {
                // Keep only a pristine, never-written archive eligible for first creation.
                if store.hasBackingFile { archive = nil }
                problem = "利用統計を保存できません。元のファイルは保持しています：\(Self.errorMessage(for: error))"
            }
        }

        // Matching IDs are acknowledged only after the snapshot and its permissions are valid.
        unsavedEngines = Self.retained(engines, at: { $0.at }, maximum: UsageMonitorArchive.maximumEngineEvents, now: now)
        unsavedTokens = Self.retained(tokens, at: { $0.at }, maximum: UsageMonitorArchive.maximumTokenEvents, now: now)
        self.engineEvents = Self.retained((candidate?.engineEvents ?? self.engineEvents) + unsavedEngines,
                                         at: { $0.at }, maximum: UsageMonitorArchive.maximumEngineEvents, now: now)
        self.tokenEvents = Self.retained((candidate?.tokenEvents ?? self.tokenEvents) + unsavedTokens,
                                        at: { $0.at }, maximum: UsageMonitorArchive.maximumTokenEvents, now: now)
    }

    public mutating func deleteAll() {
        guard var store = archive,
              store.hasBackingFile || !FileManager.default.fileExists(atPath: fileURL.path) else {
            archive = nil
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
            if store.hasBackingFile { archive = nil }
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
