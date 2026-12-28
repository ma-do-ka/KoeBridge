import Foundation

/// A take-start snapshot. Topic suggestions never enter this dictionary.
public struct LocalVocabularyCorrection: Sendable {
    private let registered: [String]
    private let learned: [LearnedTerm]

    public init(registered: [String], learned: [LearnedTerm]) {
        self.registered = registered
        self.learned = learned
    }

    public func correct(_ text: String, snippets: [SnippetRule]) -> String {
        guard !text.isEmpty else { return text }
        let terms = AgentVocabulary.terms(user: registered, learned: learned.map(\.term),
                                         registeredEnabled: true, topicEnabled: false)
        guard !terms.isEmpty else { return text }

        // All passes use the same original offsets. An edit is never input to
        // another rule, even when a learned replacement is also a trigger.
        let triggers = Set(snippets.map(\.trigger).filter { !$0.isEmpty })
        let literals = text.contains("@") ? [Self.email] : []
        let protected = ProtectedTextSpans(text, additionalPatterns: literals)
        var plan = Plan(source: text)
        for trigger in triggers { plan.reserve(trigger) }

        // Check conflicts against every pair before applying the vocabulary
        // limit. Equal-length fragments retain their original learning order.
        let accepted = Set(terms)
        let pairs = Self.index(learned, key: { $0.originalFragment }, value: { $0.term })
        let eligible = learned.filter {
            accepted.contains($0.term) && LearnedTermPolicy.normalized($0.originalFragment).count > 2
        }.sorted { $0.originalFragment.count > $1.originalFragment.count }
        for pair in eligible {
            let fragment = pair.originalFragment
            guard let candidate = pairs[fragment] else { continue }
            for range in text.ranges(of: fragment) {
                plan.match(NSRange(range, in: text), candidate: candidate, protected: protected)
            }
        }

        let spellings = Self.index(terms, key: Self.asciiKey)
        if !spellings.isEmpty {
            let spans = ProtectedTextSpans(text, additionalPatterns: literals, includeBasePattern: false)
            for (key, candidate) in spellings.sorted(by: { $0.key.count > $1.key.count }) {
                let letters = key.map { $0.isLetter ? "[\($0)\($0.uppercased())]" : String($0) }
                let body = letters.joined(separator: #"[ \t]*+-?[ \t]*+"#)
                guard let regex = try? NSRegularExpression(pattern: "(?<![a-zA-Z])" + body + "(?![a-zA-Z])") else { continue }
                for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    plan.match(match.range, candidate: candidate, protected: spans)
                }
            }
        }

        let readings = Self.index(terms, key: Self.reading)
        if !readings.isEmpty {
            // A correct compound can contain a shorter homophone when split
            // into words. Keep its original spelling intact across tokenization.
            for term in terms where term.contains(where: Reading.isJapaneseCharacter) {
                plan.reserve(term)
            }
            var offset = 0
            for token in Reading.tokenize(text) {
                let run = NSRange(location: offset, length: token.text.utf16.count)
                offset = NSMaxRange(run)
                if token.kind == .japanese {
                    plan.matchReadings(in: run, readings: readings, protected: protected)
                }
            }
        }
        return plan.result(triggers: triggers)
    }

    private typealias Reading = VocabularyReadingGeneration
    private static let email = try! NSRegularExpression(
        pattern: #"(?<![^\s@。、「」『』<>"])[^\s@。、「」『』<>"]++@[^\s@。、「」『』<>"]++"#)

    /// A collision reserves its whole match but has no replacement.
    private enum Candidate: Equatable {
        case unique(String), ambiguous
    }

    private static func index<T>(_ items: [T], key: (T) -> String?, value: (T) -> String) -> [String: Candidate] {
        var result = [String: Candidate]()
        for item in items {
            guard let key = key(item) else { continue }
            let candidate = Candidate.unique(value(item))
            if let previous = result[key], previous != candidate {
                result[key] = .ambiguous
            } else {
                result[key] = candidate
            }
        }
        return result
    }

    private static func index(_ terms: [String], key: (String) -> String?) -> [String: Candidate] {
        index(terms, key: key, value: { $0 })
    }

    private static func asciiKey(_ term: String) -> String? {
        let key = term.filter { $0 != " " && $0 != "\t" && $0 != "-" }
        guard key.count >= 3, key.contains(where: Reading.isASCIILetterCharacter),
              key.allSatisfy({ Reading.isASCIILetterCharacter($0) || Reading.isASCIIDigitCharacter($0) }) else { return nil }
        return key.lowercased()
    }

    private static func reading(_ term: String) -> String? {
        let reading: String?
        if term.allSatisfy(Reading.isJapaneseCharacter) {
            reading = Reading.japaneseKanaReading(term)
        } else if Reading.isUnambiguousAcronym(term) {
            reading = Reading.spellOutLetters(term)
        } else {
            return nil
        }
        guard let reading, reading.allSatisfy(Reading.isKanaCharacter),
              Reading.moraCount(of: reading) > 2 else { return nil }
        return Reading.canonicalHiragana(reading)
    }

    private struct Plan {
        let source: String
        var occupied = IndexSet()
        var edits: [(Range<String.Index>, String)] = []

        mutating func reserve(_ literal: String) {
            for range in source.ranges(of: literal) {
                let span = NSRange(range, in: source)
                occupied.insert(integersIn: span.location..<NSMaxRange(span))
            }
        }

        mutating func match(_ range: NSRange, candidate: Candidate, protected: ProtectedTextSpans) {
            let offsets = range.location..<NSMaxRange(range)
            guard !occupied.intersects(integersIn: offsets), !protected.intersects(range),
                  let span = Range(range, in: source) else { return }
            occupied.insert(integersIn: offsets)
            guard case .unique(let term) = candidate, source[span] != term else { return }
            edits.append((span, term))
        }

        mutating func matchReadings(in run: NSRange, readings: [String: Candidate], protected: ProtectedTextSpans) {
            // A whole kana run can be an acronym split into several Japanese
            // tokens. Otherwise only replace complete words, never substrings.
            guard !occupied.contains(integersIn: run.location..<NSMaxRange(run)) else { return }
            let text = source as NSString
            if !protected.intersects(run), let key = reading(text.substring(with: run)), let candidate = readings[key] {
                match(run, candidate: candidate, protected: protected)
                return
            }
            guard let tokenizer = CFStringTokenizerCreate(nil, source as CFString,
                CFRange(location: run.location, length: run.length), kCFStringTokenizerUnitWord,
                Locale(identifier: "ja_JP") as CFLocale) else { return }
            while CFStringTokenizerAdvanceToNextToken(tokenizer).rawValue != 0 {
                let word = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                let range = NSRange(location: word.location, length: word.length)
                guard range != run, NSIntersectionRange(range, run) == range,
                      !occupied.intersects(integersIn: range.location..<NSMaxRange(range)),
                      !protected.intersects(range),
                      let key = reading(text.substring(with: range)), let candidate = readings[key] else { continue }
                match(range, candidate: candidate, protected: protected)
            }
        }

        func result(triggers: Set<String>) -> String {
            guard !edits.isEmpty else { return source }
            let limit = max(SnippetExpander.maximumBytes, source.utf8.count)
            var result = ""
            var cursor = source.startIndex
            for (span, replacement) in edits.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
                let gap = source[cursor..<span.lowerBound]
                guard gap.utf8.count + replacement.utf8.count <= limit - result.utf8.count else { return source }
                result.append(contentsOf: gap)
                result.append(replacement)
                cursor = span.upperBound
            }
            guard source[cursor...].utf8.count <= limit - result.utf8.count else { return source }
            result.append(contentsOf: source[cursor...])
            let length = result.count
            guard length > 0, length * 2 >= source.count, length <= source.count * 2 else { return source }
            // Do not manufacture a new snippet (possibly a clipboard read).
            for trigger in triggers where result.ranges(of: trigger).count != source.ranges(of: trigger).count {
                return source
            }
            return result
        }
    }
}
