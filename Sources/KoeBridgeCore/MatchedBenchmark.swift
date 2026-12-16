/// Pairwise, per-track matched comparisons of existing benchmark metrics.
/// No filenames, transcript bodies, API keys, audio or engine handles enter this API.
public enum MatchedBenchmark {
    public struct Sample: Sendable {
        let id: String
        let digest: String?
        let bytes: Int?
        let success: Bool
        let cer: Double?
        let latency: Double?

        public init(id: String, digest: String?, bytes: Int?, success: Bool, cer: Double?, latency: Double?) {
            self.id = id
            self.digest = digest
            self.bytes = bytes
            self.success = success
            self.cer = cer
            self.latency = latency
        }
    }
    public struct Counts: Equatable, Sendable {
        public fileprivate(set) var leftLower = 0
        public fileprivate(set) var tie = 0
        public fileprivate(set) var rightLower = 0
        public var compared: Int { leftLower + tie + rightLower }

        fileprivate mutating func compare(_ left: Double?, _ right: Double?) {
            guard let left, let right, left.isFinite, right.isFinite, left >= 0, right >= 0 else { return }
            if left < right { leftLower += 1 }
            else if left > right { rightLower += 1 }
            else { tie += 1 }
        }
    }
    public struct Result: Equatable, Sendable {
        public fileprivate(set) var missingOrDuplicate = 0
        /// 記録JSON上のPCM SHA-256またはバイト数が不一致・不正な行数。
        /// 実PCMの再読込・再検証結果ではない。
        public fileprivate(set) var unverifiedPCM = 0
        public fileprivate(set) var failed = 0
        public fileprivate(set) var eligible = 0
        public fileprivate(set) var cer = Counts()
        public fileprivate(set) var latency = Counts()
    }
    private static func validDigest(_ hash: String) -> Bool {
        hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Manifest IDs are validated and unique before entering the report builder.
    /// This compares recorded PCM SHA-256 and byte-count fields only; it does not
    /// reread PCM. Tampering with or replacing recorded values is not detectable here.
    public static func summarize(ids: Set<String>, left: [Sample], right: [Sample]) -> Result {
        let a = Dictionary(grouping: left, by: \.id)
        let b = Dictionary(grouping: right, by: \.id)
        var result = Result()
        for id in ids {
            guard let first = a[id], let second = b[id], first.count == 1, second.count == 1 else {
                result.missingOrDuplicate += 1
                continue
            }
            let x = first[0], y = second[0]
            guard let hash = x.digest, validDigest(hash), y.digest == hash,
                  let count = x.bytes, count > 0, count.isMultiple(of: 2), y.bytes == count else {
                result.unverifiedPCM += 1
                continue
            }
            guard x.success && y.success else {
                result.failed += 1
                continue
            }
            result.eligible += 1
            result.cer.compare(x.cer, y.cer)
            result.latency.compare(x.latency, y.latency)
        }
        return result
    }
}
