import Foundation
import CryptoKit
import Network
import Security
import BlinkDiveMobileCore

/// Implements Poki's published Local frames v1 using only loopback. No LAN discovery,
/// passcode handling, traffic routing or device service access in the BlinkDive process.
actor LocalPhoneLink: PhoneTransport {
    private nonisolated let connection = NWConnection(host: "127.0.0.1", port: 47100, using: .tcp)
    private var received = Data()
    private var authenticated = false
    private let maxSize = 4_194_304

    nonisolated func close() { connection.cancel() }

    func exchange(_ packet: PhonePacket) async throws -> PhonePacket {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: PhonePacket.self) { group in
                group.addTask { try await self.perform(packet) }
                group.addTask {
                    try await Task.sleep(for: .seconds(packet.method == "DELETE" ? 3 : 145))
                    self.close()
                    throw PhoneIssue.timeout
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw PhoneIssue.disconnected }
                return first
            }
        } onCancel: { self.close() }
    }

    private func perform(_ packet: PhonePacket) async throws -> PhonePacket {
        if !authenticated {
            connection.start(queue: DispatchQueue(label: "com.byte271.blinkdive.loopback"))
            try await authorize()
            authenticated = true
        }
        try Task.checkCancellation()
        let id = UUID().uuidString
        var headers = ["content-type": "application/json", "accept": "application/json, text/event-stream",
                       "mcp-protocol-version": "2025-06-18"]
        if let session = packet.session { headers["mcp-session-id"] = session }
        try await send(["t":"req","id":id,"headers":headers,"method":packet.method,
                        "body":String(decoding: packet.body, as: UTF8.self)])
        let reply = try await read()
        guard reply["t"] as? String == "res", reply["id"] as? String == id,
              let status = reply["status"] as? Int, (200..<300).contains(status),
              let text = reply["body"] as? String else { throw PhoneIssue.rejected }
        let fields = reply["headers"] as? [String: String]
        return PhonePacket(session: fields?["mcp-session-id"], body: Data(text.utf8))
    }

    private func authorize() async throws {
        let hello = try await read()
        guard hello["t"] as? String == "challenge", hello["v"] as? Int == 1,
              let phone = hello["phone"] as? String, phone.utf8.count == 52,
              let encoded = hello["nonce"] as? String,
              let challenge = Data(base64Encoded: encoded), challenge.count == 32 else { throw PhoneIssue.untrusted }
        let identity = try Self.identity()
        let key = identity.publicKey.rawRepresentation
        let id = Self.base32(key)
        var nonce = Data(count: 32)
        let status = nonce.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw PhoneIssue.untrusted }
        // In LocalListener v1 a non-Wi-Fi connection (including loopback) uses the "usb" wire enum.
        let proof = try identity.signature(for: Data("poki-local-v1:\(phone):usb:".utf8) + challenge)
        let client = ["id":id,"name":"BlinkDive on this iPhone","kind":"computer","app":"BlinkDive","version":"0.2"]
        try await send(["t":"hello", "v":1, "key":key.base64EncodedString(), "sig":proof.base64EncodedString(),
                        "cnonce":nonce.base64EncodedString(), "client":client])
        var ready = try await read()
        if ready["t"] as? String == "waiting" { ready = try await read() }
        guard ready["t"] as? String == "ready", ready["v"] as? Int == 1, ready["phone"] as? String == phone,
              let keyString = ready["key"] as? String, let raw = Data(base64Encoded: keyString),
              Self.base32(raw) == phone, let signature = ready["sig"] as? String, let sig = Data(base64Encoded: signature),
              let peer = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              peer.isValidSignature(sig, for: Data("poki-local-v1-phone:\(id):".utf8) + nonce)
        else { throw PhoneIssue.untrusted }
        let store = UserDefaults.standard
        if let known = store.string(forKey: Self.pin), known != phone { throw PhoneIssue.untrusted }
        try Task.checkCancellation()
        store.set(phone, forKey: Self.pin)
    }

    static let pin = "blinkdive.phone.local.identity"
    private static func identity() throws -> Curve25519.Signing.PrivateKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.byte271.blinkdive.phone",
            kSecAttrAccount as String: "local-v1"
        ]
        var read = query
        read[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &value)
        if status == errSecSuccess, let data = value as? Data {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
        }
        guard status == errSecItemNotFound else { throw PhoneIssue.untrusted }
        let key = Curve25519.Signing.PrivateKey()
        var save = query
        save[kSecValueData as String] = key.rawRepresentation
        save[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(save as CFDictionary, nil) == errSecSuccess else { throw PhoneIssue.untrusted }
        return key
    }

    private static func base32(_ data: Data) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var buffer = 0, count = 0, result = ""
        for byte in data {
            buffer = (buffer << 8) | Int(byte)
            count += 8
            while count >= 5 {
                count -= 5
                result.append(alphabet[(buffer >> count) & 31])
            }
        }
        if count > 0 { result.append(alphabet[(buffer << (5 - count)) & 31]) }
        return result
    }

    private func send(_ frame: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: frame) + Data([10])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    private func read() async throws -> [String: Any] {
        while received.count <= maxSize {
            try Task.checkCancellation()
            if let end = received.firstIndex(of: 10) {
                let line = Data(received[..<end])
                received.removeSubrange(...end)
                guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any]
                else { throw PhoneIssue.rejected }
                return object
            }
            let more: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                    if let data, !data.isEmpty { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: PhoneIssue.disconnected) }
                }
            }
            received.append(more)
        }
        throw PhoneIssue.rejected
    }
}
