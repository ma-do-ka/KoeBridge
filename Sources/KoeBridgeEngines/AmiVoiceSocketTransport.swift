#if os(macOS)
import Foundation
import KoeBridgeCore

// Inject the wire transport so lazy setup, headers, framing, and finalization can be exercised offline.
public protocol AmiVoiceSocket: Sendable {
    var state: URLSessionTask.State { get }
    func resume()
    func receive() async throws -> URLSessionWebSocketTask.Message
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}
extension URLSessionWebSocketTask: AmiVoiceSocket {}

/// Refuses all HTTP redirects so the `Authorization: Bearer` header can never be forwarded off-host.
public final class AmiVoiceNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public override init() { super.init() }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // The nolog endpoint is fixed; never forward the API-key header elsewhere.
        completionHandler(nil)
    }
}

private final class EphemeralAmiVoiceSocket: AmiVoiceSocket, @unchecked Sendable {
    private let session: URLSession
    private let task: URLSessionWebSocketTask

    init(request: URLRequest) {
        let session = AmiVoiceSocketTransport.makeEphemeralSession()
        self.session = session
        self.task = session.webSocketTask(with: request)
    }

    var state: URLSessionTask.State { task.state }
    func resume() { task.resume() }
    func receive() async throws -> URLSessionWebSocketTask.Message { try await task.receive() }
    func send(_ message: URLSessionWebSocketTask.Message) async throws { try await task.send(message) }
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let wasSuspended = task.state == .suspended
        task.cancel(with: closeCode, reason: reason)
        if closeCode == .normalClosure && !wasSuspended {
            session.finishTasksAndInvalidate()
        } else {
            session.invalidateAndCancel()
        }
    }

    deinit {
        session.invalidateAndCancel()
    }
}

enum AmiVoiceSocketTransport {
    nonisolated static func makeEphemeralSession(
        delegate: URLSessionTaskDelegate = AmiVoiceNoRedirectDelegate()
    ) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    nonisolated static func makeDefaultSocket(for request: URLRequest) -> any AmiVoiceSocket {
        EphemeralAmiVoiceSocket(request: request)
    }

    nonisolated static func makeWebSocketRequest(apiKey: String) throws -> URLRequest {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw AmiVoiceWebSocketConnection.ConnectionError.setup(AmiVoiceProviderError(resultCode: "-").localizedDescription)
        }
        guard let url = URL(string: AmiVoiceWire.nologWebSocketEndpoint),
              url.absoluteString == AmiVoiceWire.nologWebSocketEndpoint else {
            throw AmiVoiceWebSocketConnection.ConnectionError.badURL
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        return request
    }
}
#endif
