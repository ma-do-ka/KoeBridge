import Foundation

/// A view of existing rows. No second transcript store, destination or clipboard snapshot.
public enum TakeRecovery {
    public enum Disposition: Equatable, Sendable {
        case omitted, manual, inspect
    }

    public static func disposition(_ record: TranscriptRecord) -> Disposition {
        switch record.delivery {
        case .pending, .verifiedInserted:
            return .omitted
        case .automaticPasteDisabled:
            return record.isPartial ? .inspect : .omitted
        case .blockedFocus, .missingPermission, .insertionUnavailable, .cancelledDelivery:
            guard record.kind == nil, !record.isPartial, record.review == nil || record.review?.status == .checked,
                  !record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return .inspect }
            return .manual
        case .partiallyDirect, .attemptedUnconfirmed, .interruptedDelivery,
             .recognitionInterrupted, .reviewRequired:
            return .inspect
        }
    }

    public static func unique(_ id: UUID, in rows: [TranscriptRecord]) -> TranscriptRecord? {
        let matches = rows.filter { $0.id == id }
        guard matches.count == 1, let row = matches.first, disposition(row) != .omitted else { return nil }
        return row
    }

    /// A short-lived, revocable reference. This never stores text or grants permission to post.
    public struct Intent: Equatable, Sendable {
        public let nonce: UUID
        public let recordID: UUID
        let revision: UInt64
        let deadline: ContinuousClock.Instant

        public init?(for id: UUID, rows: [TranscriptRecord], revision: UInt64,
                     now: ContinuousClock.Instant = .now) {
            guard let row = TakeRecovery.unique(id, in: rows), TakeRecovery.disposition(row) == .manual else { return nil }
            self.recordID = id
            self.revision = revision
            nonce = UUID()
            deadline = now.advanced(by: .seconds(120))
        }

        public func resolve(in rows: [TranscriptRecord], revision: UInt64,
                            now: ContinuousClock.Instant = .now) -> TranscriptRecord? {
            guard now < deadline, self.revision == revision,
                  let row = TakeRecovery.unique(recordID, in: rows),
                  TakeRecovery.disposition(row) == .manual else { return nil }
            return row
        }
    }
}
