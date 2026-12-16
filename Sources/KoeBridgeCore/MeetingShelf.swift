import Foundation

public enum MeetingShelf {
    /// Historic meeting rows use these exact marker combinations. Never infer from the text.
    public static func isMeeting(_ row: TranscriptRecord) -> Bool {
        guard row.kind == "meeting", row.audioAsset == nil, row.review == nil,
              !row.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return row.isPartial ? row.delivery == .recognitionInterrupted : row.delivery == .automaticPasteDisabled
    }

    public static func matches(_ rows: [TranscriptRecord], query: String) -> [TranscriptRecord] {
        HistorySearch.filter(rows.filter(isMeeting), query: query)
    }

    public static func current(_ id: UUID, in rows: [TranscriptRecord]) -> TranscriptRecord? {
        let found = rows.filter { $0.id == id }
        guard found.count == 1, let row = found.first, isMeeting(row) else { return nil }
        return row
    }

    public static func export(_ record: TranscriptRecord, in rows: [TranscriptRecord]) -> Data? {
        guard current(record.id, in: rows) == record else { return nil }
        let state = record.isPartial ? "途中結果" : "終了"
        let start = ISO8601DateFormatter().string(from: record.recordedAt)
        return Data("会議記録（\(state)）\n開始：\(start)\n音源別の記録です。話者の識別ではありません。\n\n\(record.text)".utf8)
    }

    public static func mayResume(_ record: TranscriptRecord, in rows: [TranscriptRecord],
                                 local: Bool, consent: Bool, permitted: Bool, busy: Bool) -> Bool {
        local && consent && permitted && !busy && current(record.id, in: rows) == record
    }
}
