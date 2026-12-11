import Foundation

/// Source labels only. A system source can contain several people or media.
public struct MeetingTranscript: Sendable {
    public static let maxOffsetSeconds: TimeInterval = 365 * 24 * 60 * 60
    public static let maximumSegments = 10_000

    // Leave room in the 12 MiB history archive for JSON escaping and segment labels.
    public static let maximumTextBytes = 1024 * 1024
    public private(set) var truncated = false
    private var textBytes = 0

    private static func sanitizedOffset(_ offset: TimeInterval) -> TimeInterval {
        guard offset.isFinite else { return 0 }
        return min(max(0, offset), maxOffsetSeconds)
    }

    public enum Source: String, Sendable {
        case microphone, system
        public var label: String { self == .microphone ? "自分［マイク］" : "相手［システム音声］" }
    }
    public struct Segment: Equatable, Sendable {
        public let source: Source
        public let offset: TimeInterval
        public let text: String
        public init(source: Source, offset: TimeInterval, text: String) {
            self.source = source
            self.offset = MeetingTranscript.sanitizedOffset(offset)
            self.text = text
        }
    }
    public private(set) var segments: [Segment] = []
    public init() {}
    public mutating func append(source: Source, offset: TimeInterval, text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !truncated, !value.isEmpty else { return }
        guard segments.count < Self.maximumSegments else { truncated = true; return }
        let remaining = Self.maximumTextBytes - textBytes
        if value.utf8.count <= remaining {
            segments.append(.init(source: source, offset: offset, text: value))
            textBytes += value.utf8.count
        } else {
            truncated = true
            var end = value.startIndex
            for character in value {
                let size = character.utf8.count
                guard size <= Self.maximumTextBytes - textBytes else { break }
                textBytes += size
                end = value.index(after: end)
            }
            if end != value.startIndex {
                segments.append(.init(source: source, offset: offset, text: String(value[..<end])))
            }
        }
    }
    public var text: String {
        segments.sorted {
            if $0.offset == $1.offset { return $0.source.rawValue < $1.source.rawValue }
            return $0.offset < $1.offset
        }.map {
            let seconds = Int(Self.sanitizedOffset($0.offset))
            return String(format: "[%02d:%02d] %@\n%@", seconds / 60, seconds % 60, $0.source.label, $0.text)
        }.joined(separator: "\n\n")
    }
}
