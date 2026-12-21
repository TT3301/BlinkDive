import Foundation

/// Fixed Pairing Protocol v1 payload encoded in the desktop QR code:
/// `{"v":1,"host":"192.168.1.2","port":12345,"sha256":"<64 lowercase hex>","token":"<43 char base64url>"}`
public struct PairingPayload: Codable, Equatable, Sendable {
    public static let protocolVersion = 1
    public static let maxAskQuestionUTF16 = 2000
    public static let maxAskAnswerUTF16 = 4000
    public static let maxDesktopCommandUTF16 = 500

    public let v: Int
    public let host: String
    public let port: Int
    public let sha256: String
    public let token: String

    public init(v: Int = 1, host: String, port: Int, sha256: String, token: String) {
        self.v = v
        self.host = host
        self.port = port
        self.sha256 = sha256
        self.token = token
    }

    /// Strict validation of Pairing Protocol v1.
    /// Production calls must leave `allowLoopbackForTesting` as `false` so only RFC 1918 private LAN IPv4 addresses are accepted.
    public static func parse(
        jsonString: String,
        allowLoopbackForTesting: Bool = false
    ) throws -> PairingPayload {
        let trimmed = jsonString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw PairingError.invalidJSON
        }
        let payload: PairingPayload
        do {
            payload = try JSONDecoder().decode(PairingPayload.self, from: data)
        } catch {
            throw PairingError.invalidJSON
        }
        try payload.validate(allowLoopbackForTesting: allowLoopbackForTesting)
        return payload
    }

    public func validate(allowLoopbackForTesting: Bool = false) throws {
        guard v == Self.protocolVersion else {
            throw PairingError.unsupportedVersion(v)
        }
        guard Self.isValidLANIPv4(host, allowLoopbackForTesting: allowLoopbackForTesting) else {
            throw PairingError.invalidHost(host)
        }
        guard (1...65535).contains(port) else {
            throw PairingError.invalidPort(port)
        }
        guard Self.isValidSHA256Hex(sha256) else {
            throw PairingError.invalidFingerprint
        }
        guard Self.isValidBase64URLToken(token) else {
            throw PairingError.invalidToken
        }
    }

    public var baseURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port
        return components.url!
    }

    public var displayAddress: String {
        "\(host):\(port)"
    }

    public var shortFingerprint: String {
        guard sha256.count >= 16 else { return sha256 }
        return "\(sha256.prefix(8))...\(sha256.suffix(8))"
    }

    /// Validates strict RFC 1918 private IPv4 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`)
    /// with no leading zeros, no whitespace, and no hostnames.
    public static func isValidLANIPv4(_ host: String, allowLoopbackForTesting: Bool = false) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.count <= 3 else { return false }
            if part.count > 1 && part.first == "0" { return false }
            guard part.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return false }
            guard let value = Int(part), (0...255).contains(value) else { return false }
            octets.append(value)
        }
        if allowLoopbackForTesting && octets == [127, 0, 0, 1] {
            return true
        }
        let a = octets[0], b = octets[1]
        if a == 10 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        return false
    }

    /// Exact 64 lowercase hexadecimal characters (`0-9a-f`).
    public static func isValidSHA256Hex(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
        }
    }

    /// Exact 43 unpadded base64url characters (`A-Z`, `a-z`, `0-9`, `-`, `_`).
    public static func isValidBase64URLToken(_ value: String) -> Bool {
        guard value.utf8.count == 43 else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 65 && byte <= 90) ||
            (byte >= 97 && byte <= 122) ||
            (byte >= 48 && byte <= 57) ||
            byte == 45 || // '-'
            byte == 95    // '_'
        }
    }
}

public struct PairingExchange: Codable, Equatable, Sendable {
    public let question: String
    public let answer: String

    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
    }
}

public struct PairingAskRequest: Codable, Equatable, Sendable {
    public let question: String
    public let previous: PairingExchange?

    public init(question: String, previous: PairingExchange? = nil) throws {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuestion.isEmpty else {
            throw PairingError.emptyInput
        }
        guard trimmedQuestion.utf16.count <= PairingPayload.maxAskQuestionUTF16 else {
            throw PairingError.questionTooLong(
                length: trimmedQuestion.utf16.count,
                limit: PairingPayload.maxAskQuestionUTF16
            )
        }
        var sanitizedPrevious: PairingExchange?
        if let prev = previous {
            let prevQ = prev.question.trimmingCharacters(in: .whitespacesAndNewlines)
            let prevA = prev.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !prevQ.isEmpty && !prevA.isEmpty {
                sanitizedPrevious = PairingExchange(
                    question: Self.truncateUTF16(prevQ, maxUnits: PairingPayload.maxAskQuestionUTF16),
                    answer: Self.truncateUTF16(prevA, maxUnits: PairingPayload.maxAskAnswerUTF16)
                )
            }
        }
        self.question = trimmedQuestion
        self.previous = sanitizedPrevious
    }

    public static func truncateUTF16(_ text: String, maxUnits: Int) -> String {
        guard text.utf16.count > maxUnits else { return text }
        var result = ""
        var count = 0
        for scalar in text.unicodeScalars {
            let scalarUnits = scalar.utf16.count
            if count + scalarUnits > maxUnits { break }
            result.unicodeScalars.append(scalar)
            count += scalarUnits
        }
        return result
    }
}

public struct PairingDesktopRequest: Codable, Equatable, Sendable {
    public let command: String

    /// Normalizes a desktop command while preserving trailing spaces for `Type ...` and
    /// `please type ...` commands (matching Windows BlinkDive's `/v1/desktop` behavior).
    public static func normalizeCommand(_ raw: String) -> String {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        let withoutLeading = raw.drop(while: { $0.isWhitespace || $0.isNewline })
        let lower = withoutLeading.lowercased()
        if lower.hasPrefix("type ") || lower.hasPrefix("please type ") {
            return String(withoutLeading.reversed().drop(while: { $0.isNewline }).reversed())
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(command: String) throws {
        let normalized = Self.normalizeCommand(command)
        guard !normalized.isEmpty else {
            throw PairingError.emptyInput
        }
        guard normalized.utf16.count <= PairingPayload.maxDesktopCommandUTF16 else {
            throw PairingError.commandTooLong(
                length: normalized.utf16.count,
                limit: PairingPayload.maxDesktopCommandUTF16
            )
        }
        self.command = normalized
    }
}

public enum DesktopCommandStatus: String, Sendable {
    case pending, running, completed, cancelled, failed

    public var isFinal: Bool { self != .pending && self != .running }
}

/// Live Windows desktop frame returned by `POST /v1/screen` over the pinned LAN bridge.
public struct DesktopScreenFrame: Codable, Equatable, Sendable {
    public let imageBase64: String
    public let width: Int
    public let height: Int
    public let windowTitle: String
    public let machineName: String

    public init(
        imageBase64: String,
        width: Int,
        height: Int,
        windowTitle: String,
        machineName: String
    ) {
        self.imageBase64 = imageBase64
        self.width = width
        self.height = height
        self.windowTitle = windowTitle
        self.machineName = machineName
    }

    public var imageData: Data? {
        Data(base64Encoded: imageBase64)
    }
}

public enum DesktopTouchAction: String, Codable, Equatable, Sendable {
    case click
    case doubleClick
    case rightClick
    case scroll
}

/// Normalized pointer/scroll command sent to `POST /v1/touch` (`nx`, `ny` in `0...1`).
public struct DesktopTouchRequest: Codable, Equatable, Sendable {
    public let action: DesktopTouchAction
    public let nx: Double
    public let ny: Double
    public let deltaY: Int

    public init(action: DesktopTouchAction, nx: Double, ny: Double, deltaY: Int = 0) throws {
        guard nx.isFinite, ny.isFinite, (0.0...1.0).contains(nx), (0.0...1.0).contains(ny) else {
            throw PairingError.invalidCoordinates
        }
        self.action = action
        self.nx = nx
        self.ny = ny
        self.deltaY = min(max(deltaY, -1800), 1800)
    }
}

public struct PairingSuccessResponse: Codable, Equatable, Sendable {
    public let answer: String
    public let receiptId: UUID?

    public init(answer: String, receiptId: UUID? = nil) {
        self.answer = answer
        self.receiptId = receiptId
    }
}

public struct PairingErrorResponse: Codable, Equatable, Sendable {
    public let error: String
}

public enum PairingError: LocalizedError, Equatable, Sendable {
    case invalidJSON
    case unsupportedVersion(Int)
    case invalidHost(String)
    case invalidPort(Int)
    case invalidFingerprint
    case invalidToken
    case emptyInput
    case invalidCoordinates
    case questionTooLong(length: Int, limit: Int)
    case commandTooLong(length: Int, limit: Int)
    case notPaired
    case sessionExpired
    case certificatePinMismatch
    case redirectBlocked(Int)
    case serverError(statusCode: Int, message: String)
    case invalidResponse
    case transportError(String)

    public var shouldDisconnectSession: Bool {
        switch self {
        case .sessionExpired, .certificatePinMismatch, .redirectBlocked:
            return true
        case .serverError(let statusCode, _):
            return statusCode == 401 || statusCode == 403
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "Invalid pairing QR code format."
        case .unsupportedVersion(let version):
            return "Unsupported pairing protocol version \(version). Expected v1."
        case .invalidHost(let host):
            return "Host '\(host)' is not a private LAN IPv4 address."
        case .invalidPort(let port):
            return "Invalid port \(port)."
        case .invalidFingerprint:
            return "Invalid TLS SHA-256 certificate fingerprint."
        case .invalidToken:
            return "Invalid pairing token format."
        case .emptyInput:
            return "Input cannot be empty."
        case .invalidCoordinates:
            return "Touch coordinates must be between 0 and 1."
        case .questionTooLong(let length, let limit):
            return "Question is \(length) UTF-16 units (limit \(limit))."
        case .commandTooLong(let length, let limit):
            return "Desktop command is \(length) UTF-16 units (limit \(limit))."
        case .notPaired:
            return "Not connected to a computer. Scan the desktop QR code first."
        case .sessionExpired:
            return "Desktop session disconnected. Re-scan the QR code on your computer."
        case .certificatePinMismatch:
            return "TLS certificate fingerprint mismatch. Connection refused for safety."
        case .redirectBlocked(let status):
            return "Unexpected redirect (HTTP \(status)) was blocked."
        case .serverError(let statusCode, let message):
            return "Computer returned HTTP \(statusCode): \(message)"
        case .invalidResponse:
            return "Unexpected response from computer."
        case .transportError(let detail):
            return "Connection failed: \(detail)"
        }
    }
}
