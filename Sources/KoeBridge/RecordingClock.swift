#if os(macOS)
import CoreMedia
import Foundation

extension RecordTime {
    static var iso: ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }
    static func now() -> Self {
        let host = CMClockGetTime(CMClockGetHostTimeClock())
        return Self(mono_ns: host.convertScale(1_000_000_000, method: .default).value, wall_iso: iso.string(from: Date()))
    }
    func at(_ ns: Int64) throws -> Self {
        let f = Self.iso
        guard ns >= mono_ns, mono_ns >= 0, let date = f.date(from: wall_iso) else { throw RecordFailure.invalid }
        return Self(mono_ns: ns, wall_iso: f.string(from: date.addingTimeInterval(Double(ns - mono_ns) / 1e9)))
    }
    func frame(_ number: Int, pts: Int64, dropped: Bool) throws -> RecordFrame {
        try RecordFrame(frame: number, mono_ns: pts, wall_iso: at(pts).wall_iso, dropped: dropped)
    }
}

extension RecordCadence {
    static func measure(_ frames: [RecordFrame]) -> Self {
        let times = frames.filter { !$0.dropped }.map { Double($0.mono_ns) }
        var failures: [String] = []
        if times.count != frames.count { failures.append("drop") }
        if times.count > 3600 { failures.append("count") }
        guard times.count >= 2, let first = times.first, let last = times.last else {
            return Self(medianNS: nil, p95NS: nil, maxNS: nil, gaps: 0, missingNS: 0,
                        failures: failures + ["insufficient"], passed: false)
        }
        let steps = zip(times, times.dropFirst()).map { $1 - $0 }.sorted()
        let n = steps.count
        let median = (steps[(n-1)/2] + steps[n/2]) / 2
        let period = (last - first) / Double(n)
        if !(1...60).contains(1e9 / period) { failures.append("rate") }
        let gaps = steps.filter { $0 > median * 1.5 + 1 }
        if median <= 0 || !gaps.isEmpty || steps.contains(where: { $0 <= 0 || $0 < median / 2 - 1 }) {
            failures.append("interval")
        }
        let drift = times.enumerated().map { abs(($0.element - first) - Double($0.offset) * period) }.max() ?? 0
        if drift > 12_000_001 { failures.append("grid") }
        if drift > period / 2 + 1 { failures.append("halfFrame") }
        return Self(medianNS: median, p95NS: steps[(95*n-1)/100], maxNS: steps.last,
                    gaps: gaps.count, missingNS: gaps.reduce(0) { $0 + ($1 - median) },
                    failures: failures, passed: failures.isEmpty)
    }
}
#endif
