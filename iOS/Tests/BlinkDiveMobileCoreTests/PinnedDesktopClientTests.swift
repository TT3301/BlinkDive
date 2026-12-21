import Foundation
import XCTest
@testable import BlinkDiveMobileCore

final class PinnedDesktopClientTests: XCTestCase {
    private let validToken = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijk0123-_"

    private struct LocalTLSServer {
        let process: Process
        let port: Int
        let sha256: String
        let tempDir: URL

        func stop() {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func startMockTLSServer(expectedToken: String, legacy: Bool = false) throws -> LocalTLSServer {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("blinkdive-tls-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let keyURL = tempDir.appendingPathComponent("server.key")
        let certURL = tempDir.appendingPathComponent("server.crt")
        let derURL = tempDir.appendingPathComponent("server.der")

        let openssl = Process()
        openssl.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        openssl.arguments = [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", keyURL.path,
            "-out", certURL.path,
            "-days", "1",
            "-subj", "/CN=127.0.0.1",
            "-addext", "subjectAltName=IP:127.0.0.1"
        ]
        openssl.standardOutput = Pipe()
        openssl.standardError = Pipe()
        try openssl.run()
        openssl.waitUntilExit()
        XCTAssertEqual(openssl.terminationStatus, 0, "openssl cert generation failed")

        let derProc = Process()
        derProc.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        derProc.arguments = ["x509", "-in", certURL.path, "-outform", "DER", "-out", derURL.path]
        derProc.standardOutput = Pipe()
        derProc.standardError = Pipe()
        try derProc.run()
        derProc.waitUntilExit()
        XCTAssertEqual(derProc.terminationStatus, 0, "openssl DER conversion failed")

        let derData = try Data(contentsOf: derURL)
        let sha256 = PinnedDesktopClient.sha256Hex(of: derData)

        let scriptURL = tempDir.appendingPathComponent("server.py")
        let pythonScript = """
        import http.server, json, ssl, sys

        EXPECTED_AUTH = "Bearer \(expectedToken)"

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, format, *args):
                pass

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length) if length > 0 else b"{}"
                auth = self.headers.get("Authorization", "")
                if auth != EXPECTED_AUTH:
                    self._send_json(401, {"error": "Unauthorized token"})
                    return
                body = json.loads(raw.decode("utf-8"))
                if self.path == "/v1/status" and body == {}:
                    if \(legacy ? "True" : "False"):
                        self._send_json(404, {"error": "Unknown endpoint."})
                    else:
                        self._send_json(200, {"answer": "Ready"})
                elif self.path == "/v1/ask":
                    q = body.get("question", "")
                    if q == "__redirect__":
                        self.send_response(302)
                        self.send_header("Location", "https://example.com/")
                        self.end_headers()
                        return
                    if q == "__error__":
                        self._send_json(400, {"error": "Bad question"})
                        return
                    if q == "__codex_offline__":
                        self._send_json(503, {"error": "Codex is not connected on this computer."})
                        return
                    prev = body.get("previous")
                    suffix = f" [prev:{prev['question']}]" if prev else ""
                    self._send_json(200, {"answer": f"Echo: {q}{suffix}"})
                elif self.path == "/v1/desktop":
                    cmd = body.get("command", "")
                    if cmd == "busy":
                        self._send_json(409, {"error": "Finish the current request on the computer first."})
                        return
                    if cmd == "tracked":
                        self._send_json(200, {"answer": "Sent", "receiptId": "623c9574-f413-4c73-894c-4533fa9042f4"})
                        return
                    self._send_json(200, {"answer": "Sent to BlinkDive. Preview and confirm on the computer."})
                elif self.path == "/v1/desktop/status" and body.get("receiptId", "").lower() == "623c9574-f413-4c73-894c-4533fa9042f4":
                    self._send_json(200, {"answer": "completed"})
                elif self.path == "/v1/screen":
                    self._send_json(200, {
                        "imageBase64": "dGVzdA==",
                        "width": 1280,
                        "height": 720,
                        "windowTitle": "Chrome",
                        "machineName": "WIN-WORKSTATION"
                    })
                elif self.path == "/v1/touch":
                    self._send_json(200, {"answer": f"Touch {body.get('action')} ok"})
                else:
                    self._send_json(404, {"error": "Not found"})

            def _send_json(self, status, obj):
                data = json.dumps(obj).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

        httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(certfile="\(certURL.path)", keyfile="\(keyURL.path)")
        httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
        print(httpd.server_address[1], flush=True)
        httpd.serve_forever()
        """
        try pythonScript.write(to: scriptURL, atomically: true, encoding: .utf8)

        let py = Process()
        py.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        py.arguments = [scriptURL.path]
        let outPipe = Pipe()
        py.standardOutput = outPipe
        py.standardError = Pipe()
        try py.run()

        // Read the bound port line from stdout.
        let handle = outPipe.fileHandleForReading
        var buffer = Data()
        while let byte = try handle.read(upToCount: 1), !byte.isEmpty {
            if byte == Data([0x0A]) { break }
            buffer.append(byte)
        }
        let portString = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(portString), port > 0 else {
            py.terminate()
            throw XCTSkip("Could not start local Python TLS mock server")
        }

        return LocalTLSServer(process: py, port: port, sha256: sha256, tempDir: tempDir)
    }

    func testStatusVerifiesNewAndLegacyBridgesAndRejectsRevokedTokens() async throws {
        for legacy in [false, true] {
            let server = try startMockTLSServer(expectedToken: validToken, legacy: legacy)
            defer { server.stop() }
            func makeClient(token: String) throws -> PinnedDesktopClient {
                let payload = PairingPayload(host: "127.0.0.1", port: server.port, sha256: server.sha256, token: token)
                return try PinnedDesktopClient(payload: payload, allowLoopbackForTesting: true)
            }
            try await makeClient(token: validToken).verifyConnection()
            let revoked = try makeClient(token: String(repeating: "a", count: 43))
            do {
                try await revoked.verifyConnection()
                XCTFail("Revoked token paired")
            } catch PairingError.serverError(401, _) {
                XCTAssertTrue(revoked.isDisconnected)
            }
        }
    }

    func testPinnedAskDesktopAndPreviousExchange() async throws {
        let server = try startMockTLSServer(expectedToken: validToken)
        defer { server.stop() }

        let payload = PairingPayload(
            v: 1,
            host: "127.0.0.1",
            port: server.port,
            sha256: server.sha256,
            token: validToken
        )
        let client = try PinnedDesktopClient(payload: payload, allowLoopbackForTesting: true)

        let answer1 = try await client.ask(question: "Hello PC")
        XCTAssertEqual(answer1, "Echo: Hello PC")

        let answer2 = try await client.ask(
            question: "Follow up",
            previous: PairingExchange(question: "Hello PC", answer: answer1)
        )
        XCTAssertEqual(answer2, "Echo: Follow up [prev:Hello PC]")

        let desktopAnswer = try await client.sendDesktopCommand("Click Settings")
        XCTAssertEqual(desktopAnswer, "Sent to BlinkDive. Preview and confirm on the computer.")
        XCTAssertFalse(client.isDisconnected)
    }

    func testReceiptLookupDoesNotResubmitAndBusyKeepsPairingAlive() async throws {
        let server = try startMockTLSServer(expectedToken: validToken)
        defer { server.stop() }
        let payload = PairingPayload(v: 1, host: "127.0.0.1", port: server.port, sha256: server.sha256, token: validToken)
        let client = try PinnedDesktopClient(payload: payload, allowLoopbackForTesting: true)
        let legacy = try await client.offerDesktopCommand("legacy")
        XCTAssertNil(legacy.receiptId)
        let sent = try await client.offerDesktopCommand("tracked")
        let id = try XCTUnwrap(sent.receiptId)
        do {
            _ = try await client.offerDesktopCommand("busy")
            XCTFail("Expected a conflict")
        } catch PairingError.serverError(409, _) {}
        let status = try await client.desktopStatus(for: id)
        XCTAssertEqual(status, .completed)
        XCTAssertTrue(status.isFinal)
        XCTAssertFalse(DesktopCommandStatus.running.isFinal)
        XCTAssertFalse(client.isDisconnected)
    }

    func testServiceUnavailableOnAskKeepsPairingAliveForDesktopCommands() async throws {
        let server = try startMockTLSServer(expectedToken: validToken)
        defer { server.stop() }

        let payload = PairingPayload(
            v: 1,
            host: "127.0.0.1",
            port: server.port,
            sha256: server.sha256,
            token: validToken
        )
        let client = try PinnedDesktopClient(payload: payload, allowLoopbackForTesting: true)

        do {
            _ = try await client.ask(question: "__codex_offline__")
            XCTFail("Expected 503 serverError")
        } catch let error as PairingError {
            XCTAssertEqual(error, .serverError(statusCode: 503, message: "Codex is not connected on this computer."))
            XCTAssertFalse(client.isDisconnected)
        }

        // Local desktop commands must still work over the same paired session.
        let desktopAnswer = try await client.sendDesktopCommand("Find Settings")
        XCTAssertEqual(desktopAnswer, "Sent to BlinkDive. Preview and confirm on the computer.")
    }

    func testRejectsWrongCertificatePin() async throws {
        let server = try startMockTLSServer(expectedToken: validToken)
        defer { server.stop() }

        let wrongPin = String(repeating: "0", count: 64)
        let payload = PairingPayload(
            v: 1,
            host: "127.0.0.1",
            port: server.port,
            sha256: wrongPin,
            token: validToken
        )
        let client = try PinnedDesktopClient(payload: payload, allowLoopbackForTesting: true)

        do {
            _ = try await client.ask(question: "Hello")
            XCTFail("Expected certificatePinMismatch")
        } catch let error as PairingError {
            XCTAssertEqual(error, .certificatePinMismatch)
            XCTAssertTrue(client.isDisconnected)
        }
    }

    func testBlocksHTTPRedirects() async throws {
        let server = try startMockTLSServer(expectedToken: validToken)
        defer { server.stop() }

        let payload = PairingPayload(
            v: 1,
            host: "127.0.0.1",
            port: server.port,
            sha256: server.sha256,
            token: validToken
        )
        let client = try PinnedDesktopClient(payload: payload, allowLoopbackForTesting: true)

        do {
            _ = try await client.ask(question: "__redirect__")
            XCTFail("Expected redirectBlocked")
        } catch let error as PairingError {
            XCTAssertEqual(error, .redirectBlocked(302))
            XCTAssertTrue(client.isDisconnected)
        }
    }

    func testUnauthorizedDisconnectsSessionAndForcesRescan() async throws {
        let server = try startMockTLSServer(expectedToken: validToken)
        defer { server.stop() }

        let wrongToken = "0000000000000000000000000000000000000000000"
        let payload = PairingPayload(
            v: 1,
            host: "127.0.0.1",
            port: server.port,
            sha256: server.sha256,
            token: wrongToken
        )
        let client = try PinnedDesktopClient(payload: payload, allowLoopbackForTesting: true)

        do {
            _ = try await client.ask(question: "Hello")
            XCTFail("Expected 401 serverError")
        } catch let error as PairingError {
            XCTAssertEqual(error, .serverError(statusCode: 401, message: "Unauthorized token"))
            XCTAssertTrue(client.isDisconnected)
        }

        // Subsequent call must fail immediately with sessionExpired.
        do {
            _ = try await client.ask(question: "Retry")
            XCTFail("Expected sessionExpired")
        } catch let error as PairingError {
            XCTAssertEqual(error, .sessionExpired)
        }
    }

    func testScreenFrameAndDirectTouchRoundTrip() async throws {
        let server = try startMockTLSServer(expectedToken: validToken)
        defer { server.stop() }

        let payload = PairingPayload(v: 1, host: "127.0.0.1", port: server.port, sha256: server.sha256, token: validToken)
        let client = try PinnedDesktopClient(payload: payload, allowLoopbackForTesting: true)

        let frame = try await client.fetchScreenFrame()
        XCTAssertEqual(frame.width, 1280)
        XCTAssertEqual(frame.height, 720)
        XCTAssertEqual(frame.windowTitle, "Chrome")
        XCTAssertEqual(frame.machineName, "WIN-WORKSTATION")
        XCTAssertEqual(frame.imageData, Data("test".utf8))

        let click = try DesktopTouchRequest(action: .click, nx: 0.4, ny: 0.6)
        let touchReply = try await client.sendTouch(click)
        XCTAssertEqual(touchReply, "Touch click ok")
    }
}
