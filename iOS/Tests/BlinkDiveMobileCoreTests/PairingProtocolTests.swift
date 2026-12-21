import XCTest
@testable import BlinkDiveMobileCore

final class PairingProtocolTests: XCTestCase {
    private let validSHA = String(repeating: "a", count: 64)
    private let validToken = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijk0123-_"

    func testValidPrivateLANPayloads() throws {
        for host in ["10.0.0.1", "172.16.0.5", "172.31.255.254", "192.168.1.42"] {
            let json = """
            {"v":1,"host":"\(host)","port":12345,"sha256":"\(validSHA)","token":"\(validToken)"}
            """
            let payload = try PairingPayload.parse(jsonString: json)
            XCTAssertEqual(payload.v, 1)
            XCTAssertEqual(payload.host, host)
            XCTAssertEqual(payload.port, 12345)
            XCTAssertEqual(payload.sha256, validSHA)
            XCTAssertEqual(payload.token, validToken)
        }
    }

    func testRejectsNonPrivateHostsAndHostnames() {
        let badHosts = [
            "127.0.0.1",
            "8.8.8.8",
            "172.15.0.1",
            "172.32.0.1",
            "192.169.1.1",
            "169.254.1.1",
            "192.168.01.2",
            "localhost",
            "desktop.local",
            "::1",
            "192.168.1.256"
        ]
        for host in badHosts {
            let json = """
            {"v":1,"host":"\(host)","port":12345,"sha256":"\(validSHA)","token":"\(validToken)"}
            """
            XCTAssertThrowsError(try PairingPayload.parse(jsonString: json), "Expected rejection for \(host)") { error in
                XCTAssertEqual(error as? PairingError, .invalidHost(host))
            }
        }
    }

    func testRejectsWrongVersionFingerprintAndToken() {
        let badVersion = """
        {"v":2,"host":"192.168.1.2","port":12345,"sha256":"\(validSHA)","token":"\(validToken)"}
        """
        XCTAssertThrowsError(try PairingPayload.parse(jsonString: badVersion)) { error in
            XCTAssertEqual(error as? PairingError, .unsupportedVersion(2))
        }

        let upperSHA = String(repeating: "A", count: 64)
        let badSHA = """
        {"v":1,"host":"192.168.1.2","port":12345,"sha256":"\(upperSHA)","token":"\(validToken)"}
        """
        XCTAssertThrowsError(try PairingPayload.parse(jsonString: badSHA)) { error in
            XCTAssertEqual(error as? PairingError, .invalidFingerprint)
        }

        let paddedToken = String(validToken.dropLast()) + "="
        let badToken = """
        {"v":1,"host":"192.168.1.2","port":12345,"sha256":"\(validSHA)","token":"\(paddedToken)"}
        """
        XCTAssertThrowsError(try PairingPayload.parse(jsonString: badToken)) { error in
            XCTAssertEqual(error as? PairingError, .invalidToken)
        }
    }

    func testUTF16LimitsForAskAndDesktop() throws {
        // Emoji uses 2 UTF-16 code units per scalar.
        let exact2000 = String(repeating: "😀", count: 1000)
        XCTAssertEqual(exact2000.utf16.count, 2000)
        let okAsk = try PairingAskRequest(question: exact2000)
        XCTAssertEqual(okAsk.question.utf16.count, 2000)

        let over2000 = exact2000 + "a"
        XCTAssertThrowsError(try PairingAskRequest(question: over2000)) { error in
            XCTAssertEqual(error as? PairingError, .questionTooLong(length: 2001, limit: 2000))
        }

        // Previous answer > 4000 UTF-16 is safely truncated without breaking surrogate pairs.
        let longAnswer = String(repeating: "😀", count: 2500)
        let withPrev = try PairingAskRequest(
            question: "Follow up",
            previous: PairingExchange(question: "Prev", answer: longAnswer)
        )
        XCTAssertEqual(withPrev.previous?.answer.utf16.count, 4000)

        // Desktop command limit: 500 UTF-16 code units.
        let exact500 = String(repeating: "a", count: 500)
        let okDesktop = try PairingDesktopRequest(command: exact500)
        XCTAssertEqual(okDesktop.command.utf16.count, 500)

        let over500 = exact500 + "b"
        XCTAssertThrowsError(try PairingDesktopRequest(command: over500)) { error in
            XCTAssertEqual(error as? PairingError, .commandTooLong(length: 501, limit: 500))
        }
    }

    func testPreservesTrailingSpacesForTypeDesktopCommands() throws {
        let req1 = try PairingDesktopRequest(command: "Type hello ")
        XCTAssertEqual(req1.command, "Type hello ")

        let req2 = try PairingDesktopRequest(command: "  please type hello   \n")
        XCTAssertEqual(req2.command, "please type hello   ")

        let reqOther = try PairingDesktopRequest(command: "  Click Save  ")
        XCTAssertEqual(reqOther.command, "Click Save")

        XCTAssertThrowsError(try PairingDesktopRequest(command: "   \t\n  ")) { error in
            XCTAssertEqual(error as? PairingError, .emptyInput)
        }

        let typeOver500 = "Type " + String(repeating: "x", count: 495) + " "
        XCTAssertEqual(typeOver500.utf16.count, 501)
        XCTAssertThrowsError(try PairingDesktopRequest(command: typeOver500)) { error in
            XCTAssertEqual(error as? PairingError, .commandTooLong(length: 501, limit: 500))
        }
    }

    func testTouchRequestValidationAndDualModePresets() throws {
        let valid = try DesktopTouchRequest(action: .click, nx: 0.5, ny: 0.25, deltaY: -4000)
        XCTAssertEqual(valid.action, .click)
        XCTAssertEqual(valid.nx, 0.5)
        XCTAssertEqual(valid.ny, 0.25)
        XCTAssertEqual(valid.deltaY, -1800)

        for (x, y) in [(-0.01, 0.5), (1.01, 0.5), (0.5, -0.5), (0.5, 1.2), (.nan, 0.5), (.infinity, 0.5)] {
            XCTAssertThrowsError(try DesktopTouchRequest(action: .click, nx: x, ny: y)) { error in
                XCTAssertEqual(error as? PairingError, .invalidCoordinates)
            }
        }

        XCTAssertEqual(BlinkDiveAppMode.allCases, [.standalonePhone, .remoteComputer])
        XCTAssertFalse(InstaBoxModelPreset.recommended.isEmpty)
        XCTAssertEqual(InstaBoxModelPreset.recommended.first?.modelID, "Qwen/Qwen3-VL-8B-Instruct-FP8")
    }
}
