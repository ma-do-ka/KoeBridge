import Foundation

public enum HistoryCopyPolicy {
    public static func canCopy(_ row: TranscriptRecord, in history: [TranscriptRecord], draft: String) -> Bool {
        let current = history.filter { $0.id == row.id }
        return current.count == 1 && current.first == row &&
            draft.utf8.count <= RecentTranscriptArchive.maximumFileBytes &&
            !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
