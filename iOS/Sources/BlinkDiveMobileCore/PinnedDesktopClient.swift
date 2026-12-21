import CryptoKit
import Foundation
import Security

/// HTTPS client for Pairing Protocol v1.
/// Verifies ONLY the exact leaf TLS certificate DER SHA-256 fingerprint for the paired host:port,
/// refuses all HTTP redirects, uses an ephemeral URLSession (no cache/cookies/credentials),
/// and invalidates the session on disconnect.
public final class PinnedDesktopClient: @unchecked Sendable {
    public let payload: PairingPayload
    private let session: URLSession
    private let delegate: PinnedTLSDelegate
    private let timeoutInterval: TimeInterval
    private let lock = NSLock()
    private var _isDisconnected = false

    public var isDisconnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isDisconnected
    }

    public init(
        payload: PairingPayload,
        timeoutInterval: TimeInterval = 90,
        allowLoopbackForTesting: Bool = false
    ) throws {
        try payload.validate(allowLoopbackForTesting: allowLoopbackForTesting)
        self.payload = payload
        self.timeoutInterval = timeoutInterval

        let delegate = PinnedTLSDelegate(
            expectedHost: payload.host,
            expectedPort: payload.port,
            expectedSHA256: payload.sha256
        )
        self.delegate = delegate

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = timeoutInterval
        config.timeoutIntervalForResource = timeoutInterval + 15

        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func disconnect() {
        lock.lock()
        let alreadyDisconnected = _isDisconnected
        _isDisconnected = true
        lock.unlock()
        if !alreadyDisconnected {
            session.invalidateAndCancel()
        }
    }

    /// `POST /v1/ask` with `Authorization: Bearer <token>`
    public func ask(question: String, previous: PairingExchange? = nil) async throws -> String {
        guard !isDisconnected else { throw PairingError.sessionExpired }
        let body = try PairingAskRequest(question: question, previous: previous)
        let data = try JSONEncoder().encode(body)
        return try await send(path: "/v1/ask", body: data).answer
    }

    /// `POST /v1/desktop` with `Authorization: Bearer <token>`
    /// Note: The Windows PC requires local confirmation before executing desktop commands.
    public func sendDesktopCommand(_ command: String) async throws -> String {
        try await offerDesktopCommand(command).answer
    }

    public func offerDesktopCommand(_ command: String) async throws -> PairingSuccessResponse {
        guard !isDisconnected else { throw PairingError.sessionExpired }
        let body = try PairingDesktopRequest(command: command)
        let data = try JSONEncoder().encode(body)
        return try await send(path: "/v1/desktop", body: data)
    }

    public func desktopStatus(for receipt: UUID) async throws -> DesktopCommandStatus {
        let body = try JSONEncoder().encode(["receiptId": receipt])
        let response = try await send(path: "/v1/desktop/status", body: body, timeout: 8)
        guard let status = DesktopCommandStatus(rawValue: response.answer) else { throw PairingError.invalidResponse }
        return status
    }

    /// `POST /v1/screen` — fetches the latest JPEG desktop snapshot from the paired Windows PC.
    public func fetchScreenFrame(timeout: TimeInterval = 6) async throws -> DesktopScreenFrame {
        guard !isDisconnected else { throw PairingError.sessionExpired }
        let data = try await sendRaw(path: "/v1/screen", body: Data("{}".utf8), timeout: timeout)
        guard let frame = try? JSONDecoder().decode(DesktopScreenFrame.self, from: data),
              frame.width > 0, frame.height > 0, !frame.imageBase64.isEmpty else {
            throw PairingError.invalidResponse
        }
        return frame
    }

    /// `POST /v1/touch` — sends a direct normalized click, double-click, right-click, or scroll to Windows.
    public func sendTouch(_ touch: DesktopTouchRequest, timeout: TimeInterval = 8) async throws -> String {
        guard !isDisconnected else { throw PairingError.sessionExpired }
        let body = try JSONEncoder().encode(touch)
        return try await send(path: "/v1/touch", body: body, timeout: timeout).answer
    }

    /// Check the paired bridge without proposing an action or spending a model request.
    public func verifyConnection() async throws {
        do {
            let answer = try await send(path: "/v1/status", body: Data("{}".utf8), timeout: 8).answer
            guard answer == "Ready" else { throw PairingError.invalidResponse }
        } catch PairingError.serverError(404, "Unknown endpoint.") {
            // Original v1 Windows builds authenticate the token before routing.
            // Accept only their exact response over the already pinned connection.
        }
    }

    private func send(path: String, body: Data, timeout: TimeInterval? = nil) async throws -> PairingSuccessResponse {
        let data = try await sendRaw(path: path, body: body, timeout: timeout)
        guard let decoded = try? JSONDecoder().decode(PairingSuccessResponse.self, from: data) else {
            throw PairingError.invalidResponse
        }
        let trimmed = decoded.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PairingError.invalidResponse
        }
        return PairingSuccessResponse(answer: trimmed, receiptId: decoded.receiptId)
    }

    private func sendRaw(path: String, body: Data, timeout: TimeInterval? = nil) async throws -> Data {
        guard !isDisconnected else { throw PairingError.sessionExpired }
        try Task.checkCancellation()

        var components = URLComponents()
        components.scheme = "https"
        components.host = payload.host
        components.port = payload.port
        components.path = path
        guard let url = components.url else {
            throw PairingError.invalidHost(payload.host)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout ?? timeoutInterval
        request.setValue("Bearer \(payload.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError {
            if urlError.code == .cancelled {
                if delegate.didRejectPin {
                    disconnect()
                    throw PairingError.certificatePinMismatch
                }
                if Task.isCancelled {
                    throw CancellationError()
                }
            }
            if delegate.didRejectPin {
                disconnect()
                throw PairingError.certificatePinMismatch
            }
            if urlError.code == .serverCertificateUntrusted ||
               urlError.code == .serverCertificateHasBadDate ||
               urlError.code == .serverCertificateNotYetValid ||
               urlError.code == .serverCertificateHasUnknownRoot ||
               urlError.code == .secureConnectionFailed {
                disconnect()
                throw PairingError.certificatePinMismatch
            }
            throw PairingError.transportError(urlError.localizedDescription)
        } catch {
            if delegate.didRejectPin {
                disconnect()
                throw PairingError.certificatePinMismatch
            }
            throw PairingError.transportError(error.localizedDescription)
        }

        try Task.checkCancellation()

        guard let http = response as? HTTPURLResponse else {
            throw PairingError.invalidResponse
        }

        if (300..<400).contains(http.statusCode) {
            disconnect()
            throw PairingError.redirectBlocked(http.statusCode)
        }

        if http.statusCode == 200 {
            return data
        }

        let errorMessage: String
        if let errBody = try? JSONDecoder().decode(PairingErrorResponse.self, from: data),
           !errBody.error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = errBody.error.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            errorMessage = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        }

        let err = PairingError.serverError(statusCode: http.statusCode, message: errorMessage)
        if err.shouldDisconnectSession {
            disconnect()
        }
        throw err
    }

    /// Computes lowercase 64-char hex SHA-256 of DER-encoded leaf certificate bytes.
    public static func sha256Hex(of derData: Data) -> String {
        let digest = SHA256.hash(data: derData)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison for two equal-length ASCII hex strings.
    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}

private final class PinnedTLSDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let expectedHost: String
    private let expectedPort: Int
    private let expectedSHA256: String
    private let lock = NSLock()
    private var _didRejectPin = false

    var didRejectPin: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _didRejectPin
    }

    init(expectedHost: String, expectedPort: Int, expectedSHA256: String) {
        self.expectedHost = expectedHost
        self.expectedPort = expectedPort
        self.expectedSHA256 = expectedSHA256
    }

    private func markPinRejected() {
        lock.lock()
        _didRejectPin = true
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        guard challenge.protectionSpace.host == expectedHost,
              challenge.protectionSpace.port == expectedPort,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            markPinRejected()
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leaf = chain.first else {
            markPinRejected()
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        let derData = SecCertificateCopyData(leaf) as Data
        let actualSHA256 = PinnedDesktopClient.sha256Hex(of: derData)

        guard PinnedDesktopClient.constantTimeEqual(actualSHA256, expectedSHA256) else {
            markPinRejected()
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        completionHandler(.useCredential, URLCredential(trust: serverTrust))
    }

    /// Pairing Protocol v1 strictly forbids HTTP redirects.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
