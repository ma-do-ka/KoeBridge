import Foundation

struct SnapshotPair {
    var entry: AmiVoiceDictionaryEntry
    var engineState: AmiVoiceDictionaryEngineState
    var payload: AmiVoiceDictionaryWordPayload
}

struct SnapshotPreparation {
    var rows: [AmiVoiceDictionaryEntry]
    var pairs: [SnapshotPair]
    var rowsChanged: Bool
    var locallyQuarantinedCount: Int
    var archivedCount: Int
    var capOverflow: Bool
}

enum AmiVoiceDictionarySnapshotBuilder {
    static func prepareSnapshot(
        _ inputRows: [AmiVoiceDictionaryEntry],
        for key: AmiVoiceDictionaryProfileKey
    ) -> SnapshotPreparation {
        var rows = inputRows
        var rowsChanged = false
        var locallyQuarantined = 0
        var pairs: [SnapshotPair] = []
        for index in rows.indices {
            guard let engineState = rows[index].engineState(for: key),
                  engineState.state.participatesInSnapshot else { continue }
            do {
                let payload = try AmiVoiceDictionaryValidator.payload(for: rows[index], engine: key.engine)
                pairs.append(SnapshotPair(entry: rows[index], engineState: engineState, payload: payload))
            } catch {
                rows[index].updateEngineState(for: key) { mutableState in
                    mutableState.state = .pendingReview
                    mutableState.dirty = true
                    mutableState.failureCount += 1
                    mutableState.lastErrorClass = .validation
                    mutableState.generation &+= 1
                }
                rowsChanged = true
                locallyQuarantined += 1
            }
        }

        pairs.sort { lhs, rhs in
            if lhs.entry.isProtected != rhs.entry.isProtected {
                return lhs.entry.isProtected && !rhs.entry.isProtected
            }
            if lhs.entry.createdAt != rhs.entry.createdAt {
                return lhs.entry.createdAt > rhs.entry.createdAt
            }
            return lhs.entry.id.uuidString < rhs.entry.id.uuidString
        }

        var archivedCount = 0
        if pairs.count > AmiVoiceDictionarySyncPolicy.hardEntryLimit {
            var activeCount = pairs.count
            var archiveIDs = Set<UUID>()
            for pair in pairs.reversed() where activeCount > AmiVoiceDictionarySyncPolicy.hardEntryLimit {
                guard pair.engineState.state == .autoSynced, !pair.entry.isProtected else { continue }
                archiveIDs.insert(pair.entry.id)
                activeCount -= 1
            }
            if !archiveIDs.isEmpty {
                for index in rows.indices where archiveIDs.contains(rows[index].id) {
                    rows[index].updateEngineState(for: key) { engineState in
                        engineState.state = .archived
                        engineState.dirty = true
                        engineState.generation &+= 1
                    }
                }
                rowsChanged = true
                archivedCount = archiveIDs.count
                pairs.removeAll { archiveIDs.contains($0.entry.id) }
            }
        }

        var capOverflow = false
        if pairs.count > AmiVoiceDictionarySyncPolicy.hardEntryLimit {
            capOverflow = true
            pairs = Array(pairs.prefix(AmiVoiceDictionarySyncPolicy.hardEntryLimit))
        }

        let family = AmiVoiceDictionaryEngineFamily(engine: key.engine)
        var seenPayloads = Set<String>()
        pairs = pairs.filter { pair in
            let dedupeKey = payloadDedupeKey(pair.payload, family: family)
            return seenPayloads.insert(dedupeKey).inserted
        }

        return SnapshotPreparation(
            rows: rows,
            pairs: pairs,
            rowsChanged: rowsChanged,
            locallyQuarantinedCount: locallyQuarantined,
            archivedCount: archivedCount,
            capOverflow: capOverflow
        )
    }

    private static func payloadDedupeKey(
        _ payload: AmiVoiceDictionaryWordPayload,
        family: AmiVoiceDictionaryEngineFamily
    ) -> String {
        switch family {
        case .hybrid:
            return [payload.written, payload.spoken ?? "", payload.className ?? ""].joined(separator: "\u{1F}")
        case .e2e:
            return [payload.written, payload.alternativeWritten ?? ""].joined(separator: "\u{1F}")
        }
    }
}
