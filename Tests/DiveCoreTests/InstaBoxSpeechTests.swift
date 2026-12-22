import XCTest
@testable import DiveCore

final class InstaBoxSpeechTests: XCTestCase {
    func testRequestUsesLocalTunnelAndNeverEmbedsKeyInAudio() throws {
        let audio = Data("RIFF-test-wave".utf8)
        let request = try InstaBoxSpeech.request(wav: audio, port: 8012, bearer: "test-secret")
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:8012/v1/audio/transcriptions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-secret")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"audio.wav\""))
        XCTAssertTrue(body.contains("RIFF-test-wave"))
        XCTAssertFalse(body.contains("test-secret"))
        XCTAssertThrowsError(try InstaBoxSpeech.request(wav: audio, port: 65536, bearer: ""))
    }

    func testASRNeedsSpokenAudioAndQuietBeforeSending() {
        var gate = InstaBoxSpeech()
        for frame in 0..<200 {
            XCTAssertNil(gate.sample(rms: frame == 34 ? 0.2 : 0, at: Double(frame) / 100))
        }
        for frame in 200..<278 {
            XCTAssertNil(gate.sample(rms: frame < 230 ? 0.1 : 0, at: Double(frame) / 100))
        }
        let segments = (278..<400).compactMap { gate.sample(rms: 0, at: Double($0) / 100) }
        XCTAssertEqual(segments.count, 1)
        XCTAssertTrue((0.8...1.3).contains(segments.first ?? 0))
    }
}
