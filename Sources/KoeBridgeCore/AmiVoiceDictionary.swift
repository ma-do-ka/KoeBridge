import CryptoKit
import Foundation

public enum AmiVoiceDictionarySamplingRate: String, CaseIterable, Codable, Sendable {
    case rate8k = "8k"
    case rate16k = "16k"
}

public struct AmiVoiceDictionaryProfileKey: Codable, Equatable, Hashable, Sendable {
    public var engine: AmiVoiceEngine
    public var samplingRate: AmiVoiceDictionarySamplingRate

    public init(engine: AmiVoiceEngine, samplingRate: AmiVoiceDictionarySamplingRate = .rate16k) {
        self.engine = engine
        self.samplingRate = samplingRate
    }

    public var storageKey: String {
        engine.rawValue + "|" + samplingRate.rawValue
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.engine.rawValue == rhs.engine.rawValue && lhs.samplingRate == rhs.samplingRate
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(engine.rawValue)
        hasher.combine(samplingRate.rawValue)
    }
}

/// Validated server-side profile identifier. `AmiVoiceWire.startCommand` owns the
/// mandatory leading colon when it builds the recognition reference; the stored
/// identifier never carries it.
public struct AmiVoiceProfileID: Codable, Equatable, Hashable, Sendable {
    public let rawValue: String

    public init?(_ rawValue: String) {
        guard let sanitized = AmiVoiceWire.sanitizeProfileId(rawValue) else { return nil }
        self.rawValue = sanitized
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let validated = Self(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid AmiVoice profile ID")
        }
        self = validated
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum AmiVoiceDictionaryEngineFamily: String, Codable, Sendable {
    case hybrid
    case e2e

    public init(engine: AmiVoiceEngine) {
        self = engine.isE2E ? .e2e : .hybrid
    }
}

public enum AmiVoiceDictionaryEntryState: String, CaseIterable, Codable, Sendable {
    case candidate
    case pendingReview = "pending_review"
    case readyToSync = "ready_to_sync"
    case autoSynced = "auto_synced"
    case syncFailed = "sync_failed"
    case autoDisabled = "auto_disabled"
    case archived
    case ignored

    public var participatesInSnapshot: Bool {
        switch self {
        case .readyToSync, .autoSynced:
            return true
        case .candidate, .pendingReview, .syncFailed, .autoDisabled, .archived, .ignored:
            return false
        }
    }
}

public enum AmiVoiceDictionarySyncErrorClass: String, Codable, Sendable {
    case authenticationMissing = "authentication_missing"
    case authenticationRejected = "authentication_rejected"
    case validation
    case network
    case timeout
    case server
    case capExceeded = "cap_exceeded"
    case profileMissing = "profile_missing"
    case store
    case unknown
}

public enum AmiVoiceDictionarySyncResultKind: String, Codable, Sendable {
    case success
    case noChanges = "no_changes"
    case disabled
    case authenticationRequired = "authentication_required"
    case authenticationRejected = "authentication_rejected"
    case validationFailed = "validation_failed"
    case temporaryFailure = "temporary_failure"
    case capExceeded = "cap_exceeded"
    case storeFailure = "store_failure"
    case alreadyInFlight = "already_in_flight"
}

public struct AmiVoiceDictionaryEngineState: Codable, Equatable, Sendable {
    public var key: AmiVoiceDictionaryProfileKey
    public var state: AmiVoiceDictionaryEntryState
    public var dirty: Bool
    public var failureCount: Int
    public var lastErrorClass: AmiVoiceDictionarySyncErrorClass?
    /// Optional human-readable detail for the last failure. Used by the sync
    /// engine to record why an entry was quarantined when the server's rejection
    /// could not be attributed to it.
    public var lastErrorDetail: String?
    public var lastSyncedAt: Date?
    public var generation: UInt64

    public init(
        key: AmiVoiceDictionaryProfileKey,
        state: AmiVoiceDictionaryEntryState = .candidate,
        dirty: Bool = false,
        failureCount: Int = 0,
        lastErrorClass: AmiVoiceDictionarySyncErrorClass? = nil,
        lastErrorDetail: String? = nil,
        lastSyncedAt: Date? = nil,
        generation: UInt64 = 0
    ) {
        self.key = key
        self.state = state
        self.dirty = dirty
        self.failureCount = failureCount
        self.lastErrorClass = lastErrorClass
        self.lastErrorDetail = lastErrorDetail
        self.lastSyncedAt = lastSyncedAt
        self.generation = generation
    }
}

public struct AmiVoiceDictionaryEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var written: String
    public var spoken: String?
    public var className: String?
    public var alternativeWritten: String?
    public var biasing: Double?
    public var isProtected: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var engineStates: [AmiVoiceDictionaryEngineState]

    public init(
        id: UUID = UUID(),
        written: String,
        spoken: String? = nil,
        className: String? = nil,
        alternativeWritten: String? = nil,
        biasing: Double? = nil,
        isProtected: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        engineStates: [AmiVoiceDictionaryEngineState] = []
    ) {
        self.id = id
        self.written = written
        self.spoken = spoken
        self.className = className
        self.alternativeWritten = alternativeWritten
        self.biasing = biasing
        self.isProtected = isProtected
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.engineStates = engineStates
    }

    public func engineState(for key: AmiVoiceDictionaryProfileKey) -> AmiVoiceDictionaryEngineState? {
        engineStates.first { $0.key == key }
    }

    public mutating func ensureEngineState(for key: AmiVoiceDictionaryProfileKey) -> AmiVoiceDictionaryEngineState {
        if let existing = engineState(for: key) { return existing }
        let created = AmiVoiceDictionaryEngineState(key: key)
        engineStates.append(created)
        return created
    }

    public mutating func updateEngineState(
        for key: AmiVoiceDictionaryProfileKey,
        _ update: (inout AmiVoiceDictionaryEngineState) -> Void
    ) {
        _ = ensureEngineState(for: key)
        guard let index = engineStates.firstIndex(where: { $0.key == key }) else { return }
        update(&engineStates[index])
    }
}

public struct AmiVoiceDictionaryWordPayload: Codable, Equatable, Sendable {
    public var written: String
    public var spoken: String?
    public var className: String?
    public var alternativeWritten: String?
    public var biasing: Double?

    private enum CodingKeys: String, CodingKey {
        case written
        case spoken
        case className = "classname"
        case alternativeWritten = "alternativewritten"
        case biasing
    }

    public init(
        written: String,
        spoken: String? = nil,
        className: String? = nil,
        alternativeWritten: String? = nil,
        biasing: Double? = nil
    ) {
        self.written = written
        self.spoken = spoken
        self.className = className
        self.alternativeWritten = alternativeWritten
        self.biasing = biasing
    }

    public static func hybrid(written: String, spoken: String, className: String? = nil) -> Self {
        Self(written: written, spoken: spoken, className: className)
    }

    public static func e2e(written: String, alternativeWritten: String? = nil, biasing: Double? = nil) -> Self {
        Self(written: written, alternativeWritten: alternativeWritten, biasing: biasing)
    }

    public func canonical(for family: AmiVoiceDictionaryEngineFamily) -> Self {
        switch family {
        case .hybrid:
            return Self(written: written, spoken: spoken, className: className)
        case .e2e:
            return Self(written: written, alternativeWritten: alternativeWritten, biasing: biasing)
        }
    }

    public static func fingerprint(
        payloads: [Self],
        family: AmiVoiceDictionaryEngineFamily
    ) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let canonicalParts = payloads
            .map { $0.canonical(for: family) }
            .compactMap { try? encoder.encode($0) }
            .map { $0.base64EncodedString() }
            .sorted()
        let joined = canonicalParts.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public enum AmiVoiceDictionaryValidationFailure: Error, Equatable, Sendable {
    case emptyWritten
    case forbiddenWrittenCharacter
    case missingSpoken
    case invalidSpoken
    case invalidAlternativeWritten
    case invalidBiasing
}

public enum AmiVoiceDictionaryValidator {
    public static func payload(
        for entry: AmiVoiceDictionaryEntry,
        engine: AmiVoiceEngine
    ) throws -> AmiVoiceDictionaryWordPayload {
        guard !entry.written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AmiVoiceDictionaryValidationFailure.emptyWritten
        }
        guard !hasForbiddenWrittenScalar(entry.written) else {
            throw AmiVoiceDictionaryValidationFailure.forbiddenWrittenCharacter
        }
        let className = nonEmpty(entry.className)
        switch AmiVoiceDictionaryEngineFamily(engine: engine) {
        case .hybrid:
            guard let spoken = entry.spoken,
                  !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AmiVoiceDictionaryValidationFailure.missingSpoken
            }
            guard !hasWhitespaceOrControlScalar(spoken) else {
                throw AmiVoiceDictionaryValidationFailure.invalidSpoken
            }
            guard isValidHybridReading(spoken) else {
                throw AmiVoiceDictionaryValidationFailure.invalidSpoken
            }
            return .hybrid(written: entry.written, spoken: spoken, className: className)
        case .e2e:
            if let alternative = entry.alternativeWritten,
               alternative.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw AmiVoiceDictionaryValidationFailure.invalidAlternativeWritten
            }
            if let biasing = entry.biasing {
                guard biasing.isFinite, biasing >= 0.0, biasing <= 1.0 else {
                    throw AmiVoiceDictionaryValidationFailure.invalidBiasing
                }
            }
            return .e2e(written: entry.written, alternativeWritten: nonEmpty(entry.alternativeWritten), biasing: entry.biasing)
        }
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return raw
    }

    private static func hasForbiddenWrittenScalar(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar == "|" || scalar == ":" || scalar.value == 0x20 || isControl(scalar)
        }
    }

    private static func hasWhitespaceOrControlScalar(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.value == 0x20 || scalar.value == 0x09 || scalar.value == 0x0A || scalar.value == 0x0D || isControl(scalar)
        }
    }

    /// Mirrors the B-2 pipeline's reading-validity guard
    /// (`VocabularyReadingGeneration.isValidHybridReading`): kana scalars plus the
    /// "." and "_" separators only. A Latin letter or any other non-kana spelling
    /// in a Hybrid `spoken` is rejected here, before the full-overwrite POST.
    private static func isValidHybridReading(_ reading: String) -> Bool {
        guard !reading.isEmpty else { return false }
        return reading.unicodeScalars.allSatisfy { scalar in
            isKanaScalar(scalar) || scalar == "." || scalar == "_"
        }
    }

    private static func isKanaScalar(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x3040 && value <= 0x309F)
            || (value >= 0x30A0 && value <= 0x30FF)
            || value == 0x3005
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value < 0x20) || (scalar.value >= 0x7F && scalar.value <= 0x9F)
    }
}

public struct AmiVoiceDictionaryEntryRejection: Equatable, Sendable {
    public enum Field: String, Equatable, Sendable {
        case written
        case spoken
        case className
        case alternativeWritten
        case unknown
    }

    public var field: Field
    public var value: String?

    public init(field: Field, value: String?) {
        self.field = field
        self.value = value
    }
}

public enum AmiVoiceDictionaryTemporaryFailure: Equatable, Sendable {
    case network
    case timeout
    case cancelled
    case serverStatus(Int)
    case unexpectedStatus(Int)
}

public enum AmiVoiceDictionaryTransportError: Error, Equatable, Sendable {
    case invalidRequest
    case authentication
    case entryValidation(AmiVoiceDictionaryEntryRejection?)
    case profileMissing
    case limitExceeded
    case temporary(AmiVoiceDictionaryTemporaryFailure)
    case malformedResponse
    case unclassified

    static func classify(_ error: Error) -> Self {
        if let typed = error as? Self { return typed }
        if error is CancellationError { return .temporary(.cancelled) }
        if error is DecodingError { return .malformedResponse }
        if error is EncodingError { return .invalidRequest }
        guard let urlError = error as? URLError else { return .unclassified }
        switch urlError.code {
        case .cancelled: return .temporary(.cancelled)
        case .timedOut: return .temporary(.timeout)
        case .badURL, .unsupportedURL: return .invalidRequest
        case .cannotParseResponse, .cannotDecodeContentData, .cannotDecodeRawData, .badServerResponse:
            return .malformedResponse
        case .networkConnectionLost, .notConnectedToInternet, .cannotFindHost,
             .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
            return .temporary(.network)
        default: return .unclassified
        }
    }

    /// A POST entry rejection is handled by the existing isolation path.
    /// A rejected GET is not evidence against any local dictionary row.
    var manualIssue: AmiVoiceDictionaryManualIssue? {
        switch self {
        case .temporary(.cancelled): return .cancelled
        case .temporary(.unexpectedStatus(_)): return .unexpectedStatus
        case .invalidRequest: return .invalidRequest
        case .malformedResponse: return .malformedResponse
        case .limitExceeded: return .requestTooLarge
        case .entryValidation(_): return .rejectedRead
        case .unclassified: return .unclassified
        case .authentication, .profileMissing, .temporary(.network),
             .temporary(.timeout), .temporary(.serverStatus(_)): return nil
        }
    }
}

public enum AmiVoiceDictionaryManualIssue: String, Sendable {
    case cancelled, invalidRequest, malformedResponse, requestTooLarge
    case rejectedRead, unexpectedStatus, unclassified
}

public protocol AmiVoiceDictionaryTransport: Sendable {
    func fetchWords(
        engine: AmiVoiceEngine,
        samplingRate: AmiVoiceDictionarySamplingRate,
        profileID: AmiVoiceProfileID,
        apiKey: String
    ) async throws -> [AmiVoiceDictionaryWordPayload]

    func replaceWords(
        engine: AmiVoiceEngine,
        samplingRate: AmiVoiceDictionarySamplingRate,
        profileID: AmiVoiceProfileID,
        apiKey: String,
        payloads: [AmiVoiceDictionaryWordPayload]
    ) async throws -> [AmiVoiceDictionaryWordPayload]
}

public final class AmiVoiceDictionaryNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public override init() { super.init() }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class AmiVoiceDictionarySessionBox: @unchecked Sendable {
    let session: URLSession

    init(session: URLSession) {
        self.session = session
    }

    deinit {
        session.invalidateAndCancel()
    }
}

public struct AmiVoiceDictionaryAPIClient: AmiVoiceDictionaryTransport {
    public typealias Perform = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public static let endpointBase = "https://acp-api.amivoice.com"

    private let perform: Perform

    public init(perform: @escaping Perform) {
        self.perform = perform
    }

    public init() {
        self.perform = Self.makeDefaultPerform()
    }

    public static func makeEphemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration, delegate: AmiVoiceDictionaryNoRedirectDelegate(), delegateQueue: nil)
    }

    private static func makeDefaultPerform() -> Perform {
        let box = AmiVoiceDictionarySessionBox(session: makeEphemeralSession())
        return { request in
            let (data, response) = try await box.session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AmiVoiceDictionaryTransportError.malformedResponse
            }
            return (data, http)
        }
    }

    public static func makeURL(
        engine: AmiVoiceEngine,
        samplingRate: AmiVoiceDictionarySamplingRate,
        profileID: AmiVoiceProfileID
    ) throws -> URL {
        let raw = endpointBase + "/profilewords/" + engine.rawValue + "/" + profileID.rawValue
        guard var components = URLComponents(string: raw) else {
            throw AmiVoiceDictionaryTransportError.invalidRequest
        }
        components.queryItems = [URLQueryItem(name: "adf", value: samplingRate.rawValue)]
        guard let url = components.url else {
            throw AmiVoiceDictionaryTransportError.invalidRequest
        }
        return url
    }

    public static func makeRequest(
        method: String,
        engine: AmiVoiceEngine,
        samplingRate: AmiVoiceDictionarySamplingRate,
        profileID: AmiVoiceProfileID,
        apiKey: String,
        payloads: [AmiVoiceDictionaryWordPayload]? = nil
    ) throws -> URLRequest {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw AmiVoiceDictionaryTransportError.authentication }
        var request = URLRequest(url: try makeURL(engine: engine, samplingRate: samplingRate, profileID: profileID))
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let payloads {
            struct Body: Encodable { let profilewords: [AmiVoiceDictionaryWordPayload] }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            request.httpBody = try encoder.encode(Body(profilewords: payloads))
        }
        return request
    }

    public func fetchWords(
        engine: AmiVoiceEngine,
        samplingRate: AmiVoiceDictionarySamplingRate,
        profileID: AmiVoiceProfileID,
        apiKey: String
    ) async throws -> [AmiVoiceDictionaryWordPayload] {
        let request = try Self.makeRequest(
            method: "GET",
            engine: engine,
            samplingRate: samplingRate,
            profileID: profileID,
            apiKey: apiKey
        )
        let data = try await execute(request)
        return try Self.decodeWords(from: data)
    }

    public func replaceWords(
        engine: AmiVoiceEngine,
        samplingRate: AmiVoiceDictionarySamplingRate,
        profileID: AmiVoiceProfileID,
        apiKey: String,
        payloads: [AmiVoiceDictionaryWordPayload]
    ) async throws -> [AmiVoiceDictionaryWordPayload] {
        let request = try Self.makeRequest(
            method: "POST",
            engine: engine,
            samplingRate: samplingRate,
            profileID: profileID,
            apiKey: apiKey,
            payloads: payloads
        )
        let data = try await execute(request)
        return try Self.decodeWords(from: data)
    }

    private func execute(_ request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await perform(request)
            try Self.throwIfError(response: response, data: data)
            return data
        } catch {
            throw AmiVoiceDictionaryTransportError.classify(error)
        }
    }

    private static func decodeWords(from data: Data) throws -> [AmiVoiceDictionaryWordPayload] {
        struct Body: Decodable { let profilewords: [AmiVoiceDictionaryWordPayload] }
        guard let decoded = try? JSONDecoder().decode(Body.self, from: data) else {
            throw AmiVoiceDictionaryTransportError.malformedResponse
        }
        return decoded.profilewords
    }

    private static func throwIfError(response: HTTPURLResponse, data: Data) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        switch response.statusCode {
        case 400, 422:
            // Do not quarantine an arbitrary word for an unrelated 400/422.
            guard let rejection = parseEntryRejection(from: data),
                  rejection.field != .unknown, let value = rejection.value,
                  !value.trimmingCharacters(
                    in: .whitespacesAndNewlines.union(.controlCharacters)
                  ).isEmpty else {
                throw AmiVoiceDictionaryTransportError.invalidRequest
            }
            throw AmiVoiceDictionaryTransportError.entryValidation(rejection)
        case 401, 403:
            throw AmiVoiceDictionaryTransportError.authentication
        case 404:
            throw AmiVoiceDictionaryTransportError.profileMissing
        case 413:
            throw AmiVoiceDictionaryTransportError.limitExceeded
        case 408, 409, 425, 429:
            throw AmiVoiceDictionaryTransportError.temporary(.serverStatus(response.statusCode))
        default:
            if response.statusCode >= 500 {
                throw AmiVoiceDictionaryTransportError.temporary(.serverStatus(response.statusCode))
            }
            throw AmiVoiceDictionaryTransportError.temporary(.unexpectedStatus(response.statusCode))
        }
    }

    private static func parseEntryRejection(from data: Data) -> AmiVoiceDictionaryEntryRejection? {
        struct ErrorBody: Decodable { let message: String? }
        guard let message = try? JSONDecoder().decode(ErrorBody.self, from: data).message else { return nil }
        let patterns: [(String, AmiVoiceDictionaryEntryRejection.Field)] = [
            ("invalid written: ", .written),
            ("invalid spoken: ", .spoken),
            ("invalid class name: ", .className),
            ("invalid alternative written: ", .alternativeWritten)
        ]
        for (prefix, field) in patterns where message.hasPrefix(prefix) {
            return AmiVoiceDictionaryEntryRejection(field: field, value: String(message.dropFirst(prefix.count)))
        }
        if message.hasPrefix("invalid ") {
            return AmiVoiceDictionaryEntryRejection(field: .unknown, value: nil)
        }
        return nil
    }
}

public struct AmiVoiceDictionaryProfile: Codable, Equatable, Sendable {
    public var key: AmiVoiceDictionaryProfileKey
    public var profileID: AmiVoiceProfileID
    public var lastSyncedFingerprint: String?
    public var lastSyncAt: Date?
    public var lastResult: AmiVoiceDictionarySyncResultKind?
    public var lastErrorClass: AmiVoiceDictionarySyncErrorClass?
    public var consecutiveTemporaryFailures: Int
    public var backoffUntil: Date?
    public var authenticationBlocked: Bool
    // Optional raw code keeps old profiles decodable in both directions.
    // Never persist server text or an entry value here.
    var manualIssueCode: String? = nil

    public init(
        key: AmiVoiceDictionaryProfileKey,
        profileID: AmiVoiceProfileID,
        lastSyncedFingerprint: String? = nil,
        lastSyncAt: Date? = nil,
        lastResult: AmiVoiceDictionarySyncResultKind? = nil,
        lastErrorClass: AmiVoiceDictionarySyncErrorClass? = nil,
        consecutiveTemporaryFailures: Int = 0,
        backoffUntil: Date? = nil,
        authenticationBlocked: Bool = false
    ) {
        self.key = key
        self.profileID = profileID
        self.lastSyncedFingerprint = lastSyncedFingerprint
        self.lastSyncAt = lastSyncAt
        self.lastResult = lastResult
        self.lastErrorClass = lastErrorClass
        self.consecutiveTemporaryFailures = consecutiveTemporaryFailures
        self.backoffUntil = backoffUntil
        self.authenticationBlocked = authenticationBlocked
    }
}

public struct AmiVoiceDictionarySyncStatus: Codable, Equatable, Sendable {
    public var automaticSyncEnabled: Bool
    public var lastResult: AmiVoiceDictionarySyncResultKind?
    public var pendingCount: Int
    public var quarantinedCount: Int
    public var pendingReviewCount: Int
    public var lastErrorClass: AmiVoiceDictionarySyncErrorClass?
    public var lastSyncAt: Date?
    public var backoffUntil: Date?
    public var activeProfileID: String?
    public var softCapExceeded: Bool
    private var manualIssueCode: String? = nil
    public var manualIssue: AmiVoiceDictionaryManualIssue? {
        guard lastResult == .temporaryFailure, lastErrorClass == .unknown else { return nil }
        return manualIssueCode.flatMap { AmiVoiceDictionaryManualIssue(rawValue: $0) } ?? .unclassified
    }

    public init(
        automaticSyncEnabled: Bool,
        lastResult: AmiVoiceDictionarySyncResultKind?,
        pendingCount: Int,
        quarantinedCount: Int,
        pendingReviewCount: Int,
        lastErrorClass: AmiVoiceDictionarySyncErrorClass?,
        lastSyncAt: Date?,
        backoffUntil: Date?,
        activeProfileID: String?,
        softCapExceeded: Bool
    ) {
        self.automaticSyncEnabled = automaticSyncEnabled
        self.lastResult = lastResult
        self.pendingCount = pendingCount
        self.quarantinedCount = quarantinedCount
        self.pendingReviewCount = pendingReviewCount
        self.lastErrorClass = lastErrorClass
        self.lastSyncAt = lastSyncAt
        self.backoffUntil = backoffUntil
        self.activeProfileID = activeProfileID
        self.softCapExceeded = softCapExceeded
    }

    public static func make(
        automaticSyncEnabled: Bool,
        entries: [AmiVoiceDictionaryEntry],
        profile: AmiVoiceDictionaryProfile?,
        key: AmiVoiceDictionaryProfileKey
    ) -> Self {
        let states = entries.compactMap { $0.engineState(for: key) }
        let pendingCount = states.filter { $0.dirty && $0.state.participatesInSnapshot }.count
        // Sync quarantine and the pre-flight hold queue are distinct states: only
        // `.syncFailed` is a server-side quarantine, while `.pendingReview` waits
        // for the user to resolve a locally invalid entry.
        let quarantinedCount = states.filter { $0.state == .syncFailed }.count
        let pendingReviewCount = states.filter { $0.state == .pendingReview }.count
        let activeCount = states.filter { $0.state.participatesInSnapshot }.count
        var result = Self(
            automaticSyncEnabled: automaticSyncEnabled,
            lastResult: profile?.lastResult,
            pendingCount: pendingCount,
            quarantinedCount: quarantinedCount,
            pendingReviewCount: pendingReviewCount,
            lastErrorClass: profile?.lastErrorClass,
            lastSyncAt: profile?.lastSyncAt,
            backoffUntil: profile?.backoffUntil,
            activeProfileID: AmiVoiceDictionarySyncPolicy.recognitionProfileID(
                automaticSyncEnabled: automaticSyncEnabled,
                entries: entries,
                profile: profile,
                key: key
            ),
            softCapExceeded: activeCount >= AmiVoiceDictionarySyncPolicy.softEntryLimit
        )
        result.manualIssueCode = profile?.manualIssueCode
        return result
    }
}

/// Local, paired vocabulary deletion only. Never a remote receipt.
public enum VocabularySaveReceipt: String, Sendable {
    case noRecord, verified, notWritten, interrupted
    case learnedOnly, entriesOnly, neitherVerified

    public var warning: String? {
        switch self {
        case .noRecord, .verified: return nil
        case .notWritten: return "削除を開始できませんでした。辞書と学習元の最新の内容を確認してください。"
        case .interrupted: return "前回の削除結果は未確認です。辞書と学習元の両方を確認してください。"
        case .learnedOnly: return "学習元の変更は確認できましたが、辞書への保存は未確認です。"
        case .entriesOnly: return "辞書の変更は確認できましたが、学習元への保存は未確認です。"
        case .neitherVerified: return "辞書と学習元の保存を確認できません。両方の内容を確認してください。"
        }
    }
}

public final class AmiVoiceDictionarySyncStore: @unchecked Sendable {
    public static let entriesKey = "amiVoiceDictionaryEntries"
    public static let profilesKey = "amiVoiceDictionaryProfiles"
    public static let automaticSyncEnabledKey = "amiVoiceDictionaryAutoSyncEnabled"
    public static let snapshotsKey = "amiVoiceDictionarySyncSnapshots"
    public static let monitoringRecordsKey = "amiVoiceDictionaryMonitoringRecords"
    public static let observedCorrectionsKey = "amiVoiceDictionaryObservedCorrections"

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var entriesStore: SettingsArray<AmiVoiceDictionaryEntry>
    private var activeReflections: [AmiVoiceDictionaryProfileKey: UInt64] = [:]
    private var profilesStore: SettingsArray<AmiVoiceDictionaryProfile>
    private var snapshotsStore: SettingsArray<AmiVoiceDictionarySyncSnapshot>
    private var monitoringStore: SettingsArray<AmiVoiceDictionaryMonitoringRecord>
    private var observedCorrectionsStore: SettingsArray<AmiVoiceDictionaryObservedCorrection>

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entriesStore = SettingsArray(Self.entriesKey, defaults: defaults)
        profilesStore = SettingsArray(Self.profilesKey, defaults: defaults)
        snapshotsStore = SettingsArray(Self.snapshotsKey, defaults: defaults)
        monitoringStore = SettingsArray(Self.monitoringRecordsKey, defaults: defaults)
        observedCorrectionsStore = SettingsArray(Self.observedCorrectionsKey, defaults: defaults)
    }

    public var automaticSyncEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return defaults.bool(forKey: Self.automaticSyncEnabledKey)
        }
        set {
            lock.lock()
            defaults.set(newValue, forKey: Self.automaticSyncEnabledKey)
            lock.unlock()
        }
    }

    public func loadEntries() -> [AmiVoiceDictionaryEntry] {
        lock.lock()
        defer { lock.unlock() }
        recoverCorruptValuesLocked()
        return entriesStore.rows
    }

    @discardableResult public func saveEntries(_ rows: [AmiVoiceDictionaryEntry]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entriesStore.save(rows)
    }

    /// A POST ticket owns an attempt, not every later revision of the row.
    /// Apply only matching rejections under the same writer lock as paired deletes.
    /// nil = unverified store/owner; zero = all rejected rows changed or vanished.
    func quarantineSentRows(
        _ ids: Set<UUID>, sent: [SnapshotPair], detail: String?,
        for key: AmiVoiceDictionaryProfileKey, ownedBy ticket: UInt64
    ) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard activeReflections[key] == ticket, reflectionLocked(key) == ticket else { return nil }
        guard !ids.isEmpty else { return 0 }
        var rows = entriesStore.rows
        let current = SettingsArray<AmiVoiceDictionaryEntry>(Self.entriesKey, defaults: defaults)
        guard current.state != .corrupt, current.rows == rows else { return nil }
        var revisions: [UUID: AmiVoiceDictionaryEntry] = [:]
        for pair in sent where ids.contains(pair.entry.id) {
            guard revisions.updateValue(pair.entry, forKey: pair.entry.id) == nil else { return nil }
        }
        var count = 0
        for index in rows.indices {
            let row = rows[index]
            guard var expected = revisions[row.id],
                  let state = row.engineState(for: key), state.state.participatesInSnapshot,
                  expected.engineState(for: key) == state else { continue }
            // Changes on a different profile do not invalidate this profile.
            // Compare the content too: a recreated row may reuse generation 1.
            expected.engineStates = row.engineStates
            guard expected == row else { continue }
            rows[index].updateEngineState(for: key) { state in
                state.state = .syncFailed
                state.dirty = true
                state.failureCount += 1
                state.lastErrorClass = .validation
                state.lastErrorDetail = detail
                state.generation &+= 1
            }
            count += 1
        }
        guard count > 0 else { return 0 }
        guard entriesStore.save(rows) else { return nil }
        let readback = SettingsArray<AmiVoiceDictionaryEntry>(Self.entriesKey, defaults: defaults)
        guard readback.state == .loaded, readback.rows == rows else { return nil }
        return count
    }

    static let vocabularyReceiptKey = "amiVoiceVocabularyDeleteReceiptV1"
    private var currentDeleteReceipt: VocabularySaveReceipt = .noRecord

    public var vocabularySaveReceipt: VocabularySaveReceipt {
        lock.lock()
        defer { lock.unlock() }
        if currentDeleteReceipt != .noRecord { return currentDeleteReceipt }
        guard let raw = defaults.object(forKey: Self.vocabularyReceiptKey) else { return .noRecord }
        guard let text = raw as? String, let saved = VocabularySaveReceipt(rawValue: text) else {
            return .interrupted
        }
        switch saved {
        case .learnedOnly, .entriesOnly, .neitherVerified: return saved
        default: return .interrupted // Only failures may survive a restart.
        }
    }

    private func setDeleteReceiptLocked(_ receipt: VocabularySaveReceipt) -> Bool {
        currentDeleteReceipt = receipt
        if receipt == .verified {
            defaults.removeObject(forKey: Self.vocabularyReceiptKey)
            guard defaults.object(forKey: Self.vocabularyReceiptKey) == nil else {
                currentDeleteReceipt = .interrupted
                return false
            }
            return true
        }
        defaults.set(receipt.rawValue, forKey: Self.vocabularyReceiptKey)
        return defaults.string(forKey: Self.vocabularyReceiptKey) == receipt.rawValue
    }

    /// The dictionary and its learned source are separate defaults values.
    /// Validate and encode both under the writer lock before changing either.
    /// UserDefaults itself provides no cross-process transaction or fsync receipt.
    public func removeVocabularyEntries(_ ids: Set<UUID>?, learnedTerms: inout SettingsArray<LearnedTerm>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let old = entriesStore.rows
        let removedIDs = ids ?? Set(old.map(\.id))
        let remaining = old.filter { !removedIDs.contains($0.id) }
        let terms = learnedTerms.rows.filter { !removedIDs.contains($0.id) }
        guard !Task.isCancelled,
              let rowData = entriesStore.prepareSave(remaining),
              let termData = learnedTerms.prepareSave(terms) else {
            if defaults.object(forKey: Self.vocabularyReceiptKey) == nil {
                currentDeleteReceipt = .notWritten
            }
            return false
        }

        // Keep the visible row retryable if the second write fails. Never
        // revert over a competing writer. No rows or identifiers in the receipt.
        guard setDeleteReceiptLocked(.interrupted) else { return false }
        let mustWriteTerms = terms.count != learnedTerms.rows.count
        let termsReady = mustWriteTerms
            ? learnedTerms.writeVocabularyAndVerify(data: termData)
            : learnedTerms.checkVocabularySnapshot()
        var entriesWritten = false
        if termsReady && !Task.isCancelled {
            entriesWritten = entriesStore.writeVocabularyAndVerify(data: rowData)
        }
        let termsOK = learnedTerms.checkVocabularySnapshot() && termsReady
        let entriesOK = entriesStore.checkVocabularySnapshot() && entriesWritten
        guard entriesOK && termsOK else {
            let receipt: VocabularySaveReceipt = entriesOK ? .entriesOnly
                : (termsOK && mustWriteTerms ? .learnedOnly : .neitherVerified)
            _ = setDeleteReceiptLocked(receipt)
            return false
        }
        return setDeleteReceiptLocked(.verified)
    }

    func removeVocabularyEntries(_ ids: Set<UUID>?) -> Bool {
        var learned = SettingsArray<LearnedTerm>("learnedTerms", defaults: defaults)
        return removeVocabularyEntries(ids, learnedTerms: &learned)
    }

    public func loadProfiles() -> [AmiVoiceDictionaryProfile] {
        lock.lock()
        defer { lock.unlock() }
        recoverCorruptValuesLocked()
        return profilesStore.rows
    }

    @discardableResult public func saveProfiles(_ rows: [AmiVoiceDictionaryProfile]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return profilesStore.save(rows)
    }

    public func profile(for key: AmiVoiceDictionaryProfileKey) -> AmiVoiceDictionaryProfile? {
        loadProfiles().first { $0.key == key }
    }

    public func loadSnapshots() -> [AmiVoiceDictionarySyncSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        recoverCorruptValuesLocked()
        return snapshotsStore.rows
    }

    @discardableResult public func saveSnapshots(_ rows: [AmiVoiceDictionarySyncSnapshot]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return snapshotsStore.save(rows)
    }

    /// Appends one snapshot and prunes each profile's history to the most
    /// recent `AmiVoiceDictionaryMonitoringPolicy.snapshotRetentionLimit`
    /// rows (U-03).
    @discardableResult public func appendSnapshot(_ snapshot: AmiVoiceDictionarySyncSnapshot) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // This path reads rows directly, so it must run the same recovery the
        // load paths perform — otherwise a corrupt snapshots value makes every
        // save fail and appended snapshots are silently dropped.
        recoverCorruptValuesLocked()
        var rows = snapshotsStore.rows
        rows.append(snapshot)
        // Later array position wins on equal timestamps: it is the newer append.
        let newestFirst = rows.enumerated().sorted { lhs, rhs in
            if lhs.element.createdAt != rhs.element.createdAt {
                return lhs.element.createdAt > rhs.element.createdAt
            }
            return lhs.offset > rhs.offset
        }
        var keptIDs = Set<UUID>()
        var counts: [AmiVoiceDictionaryProfileKey: Int] = [:]
        for row in newestFirst {
            let count = counts[row.element.profileKey, default: 0]
            guard count < AmiVoiceDictionaryMonitoringPolicy.snapshotRetentionLimit else { continue }
            counts[row.element.profileKey] = count + 1
            keptIDs.insert(row.element.id)
        }
        return snapshotsStore.save(rows.filter { keptIDs.contains($0.id) })
    }

    /// Snapshot history for one profile, newest first.
    public func snapshots(for key: AmiVoiceDictionaryProfileKey) -> [AmiVoiceDictionarySyncSnapshot] {
        loadSnapshots()
            .enumerated()
            .filter { $0.element.profileKey == key }
            .sorted { lhs, rhs in
                if lhs.element.createdAt != rhs.element.createdAt {
                    return lhs.element.createdAt > rhs.element.createdAt
                }
                return lhs.offset > rhs.offset
            }
            .map(\.element)
    }

    /// The most recent snapshot whose send was reflected for this profile.
    public func latestReflectedSnapshot(for key: AmiVoiceDictionaryProfileKey) -> AmiVoiceDictionarySyncSnapshot? {
        snapshots(for: key).first { $0.status == .reflected }
    }

    public func loadMonitoringRecords() -> [AmiVoiceDictionaryMonitoringRecord] {
        lock.lock()
        defer { lock.unlock() }
        recoverCorruptValuesLocked()
        return monitoringStore.rows
    }

    @discardableResult public func saveMonitoringRecords(_ rows: [AmiVoiceDictionaryMonitoringRecord]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return monitoringStore.save(rows)
    }

    public func loadObservedCorrections() -> [AmiVoiceDictionaryObservedCorrection] {
        lock.lock()
        defer { lock.unlock() }
        recoverCorruptValuesLocked()
        return observedCorrectionsStore.rows
    }

    @discardableResult public func saveObservedCorrections(_ rows: [AmiVoiceDictionaryObservedCorrection]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return observedCorrectionsStore.save(rows)
    }

    public func resetCorruptValues() {
        lock.lock()
        defer { lock.unlock() }
        recoverCorruptValuesLocked()
    }

    /// A persisted value that no longer decodes used to wedge every sync into
    /// `storeFailure`, because both load and save refuse a corrupt store. Recovery
    /// on the load path drops the unreadable value so the sync can run again from
    /// the empty store. The same fail-safe applies to the B-3 stores: a corrupt
    /// snapshot or monitoring value is dropped (counters reset, history lost)
    /// without ever touching the dictionary entries themselves.
    private func recoverCorruptValuesLocked() {
        if entriesStore.state == .corrupt { entriesStore.resetCorruptValue() }
        if profilesStore.state == .corrupt { profilesStore.resetCorruptValue() }
        if snapshotsStore.state == .corrupt { snapshotsStore.resetCorruptValue() }
        if monitoringStore.state == .corrupt { monitoringStore.resetCorruptValue() }
        if observedCorrectionsStore.state == .corrupt { observedCorrectionsStore.resetCorruptValue() }
    }
}

public enum AmiVoiceDictionarySyncPolicy {
    public static let softEntryLimit = 800
    public static let hardEntryLimit = 1_000
    public static let defaultDebounceInterval: TimeInterval = 300
    public static let temporaryFailureBaseBackoff: TimeInterval = 30
    public static let temporaryFailureMaximumBackoff: TimeInterval = 3_600
    public static let maximumAutomaticRetryCount = 5
    public static let maximumValidationIsolationAttempts = 8

    public static func recognitionProfileID(
        automaticSyncEnabled: Bool,
        entries: [AmiVoiceDictionaryEntry],
        profile: AmiVoiceDictionaryProfile?,
        key: AmiVoiceDictionaryProfileKey
    ) -> String? {
        guard automaticSyncEnabled, let profile else { return nil }
        let hasSyncedWord = entries.contains { entry in
            entry.engineState(for: key)?.state == .autoSynced
        }
        guard hasSyncedWord else { return nil }
        return profile.profileID.rawValue
    }

    public static func temporaryBackoff(failureCount: Int) -> TimeInterval {
        let clampedCount = max(1, failureCount)
        let exponent = min(clampedCount - 1, 7)
        let multiplier = pow(2.0, Double(exponent))
        return min(temporaryFailureMaximumBackoff, temporaryFailureBaseBackoff * multiplier)
    }
}

// The only new persisted value is an opaque generation number per engine/rate.
// Read-after-write is not a cross-process transaction or an fsync guarantee.
extension AmiVoiceDictionarySyncStore {
    static func reflectionKey(_ key: AmiVoiceDictionaryProfileKey) -> String {
        "amiVoiceUnverifiedOverwriteV1." + key.storageKey
    }

    private func reflectionLocked(_ key: AmiVoiceDictionaryProfileKey) -> UInt64? {
        guard let raw = defaults.object(forKey: Self.reflectionKey(key)) else { return nil }
        guard let text = raw as? String, let value = UInt64(text), text == String(value) else {
            return 0 // A malformed receipt must not silently allow another overwrite.
        }
        return value
    }

    func pendingReflection(_ key: AmiVoiceDictionaryProfileKey) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return reflectionLocked(key)
    }

    func showsInterruptedReflection(_ key: AmiVoiceDictionaryProfileKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return reflectionLocked(key) != nil && activeReflections[key] == nil
    }

    var currentSyncConsent: AmiVoiceDictionarySyncConsent? {
        AmiVoiceDictionarySyncConsentStore(defaults: defaults).recordedConsent
    }

    func currentDictionaryMatches(
        _ rows: [AmiVoiceDictionaryEntry], profile: AmiVoiceDictionaryProfile
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let current = SettingsArray<AmiVoiceDictionaryEntry>(Self.entriesKey, defaults: defaults)
        let profiles = SettingsArray<AmiVoiceDictionaryProfile>(Self.profilesKey, defaults: defaults)
        let owners = profiles.rows.filter { $0.key == profile.key }
        // Compare persisted values to the canonical writer, including any
        // normalized optional diagnostics, not the pre-normalization input.
        return current.state != .corrupt && current.rows == rows
            && profiles.rows == profilesStore.rows && owners.count == 1
            && owners.first?.profileID == profile.profileID
            && owners.first?.lastSyncAt == profile.lastSyncAt
    }

    func beginReflection(_ key: AmiVoiceDictionaryProfileKey, replacing prior: UInt64?) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        guard defaults.bool(forKey: Self.automaticSyncEnabledKey),
              activeReflections[key] == nil, prior != 0, reflectionLocked(key) == prior else { return nil }
        var next = UInt64.random(in: 1...UInt64.max)
        if next == prior { next = next == UInt64.max ? 1 : next + 1 }
        defaults.set(String(next), forKey: Self.reflectionKey(key))
        guard reflectionLocked(key) == next else { return nil }
        activeReflections[key] = next
        return next
    }

    func releaseReflection(_ key: AmiVoiceDictionaryProfileKey, ownedBy token: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if activeReflections[key] == token { activeReflections[key] = nil }
    }

    func ownsReflection(_ key: AmiVoiceDictionaryProfileKey, token: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeReflections[key] == token && reflectionLocked(key) == token
    }

    func resolveReflection(
        _ key: AmiVoiceDictionaryProfileKey, ownedBy token: UInt64,
        confirmedEntryRejection: Bool = false,
        requiringManualHold issue: AmiVoiceDictionaryManualIssue? = nil
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard confirmedEntryRejection || defaults.bool(forKey: Self.automaticSyncEnabledKey),
              activeReflections[key] == token, reflectionLocked(key) == token else { return false }
        if let issue {
            // A successful set() alone does not prove the hold can be reloaded.
            // Re-read in process under the writer lock; this is not an fsync.
            let readback = SettingsArray<AmiVoiceDictionaryProfile>(Self.profilesKey, defaults: defaults)
            let matches = readback.rows.filter { $0.key == key }
            guard readback.state == .loaded, readback.rows == profilesStore.rows,
                  matches.count == 1, let saved = matches.first,
                  saved.lastResult == .temporaryFailure, saved.lastErrorClass == .unknown,
                  saved.manualIssueCode == issue.rawValue else { return false }
        }
        defaults.removeObject(forKey: Self.reflectionKey(key))
        return reflectionLocked(key) == nil
    }
}
