import XCTest
@testable import DiveCore

final class SpeechPauseTests: XCTestCase {
    private func rms(_ db: Float) -> Float {
        pow(10, db / 20)
    }

    /// Feed a scripted level sequence in 20 ms chunks, returning the first
    /// time the gate reports quiet.
    private func quietAt(_ script: [(db: Float, seconds: TimeInterval)]) -> TimeInterval? {
        var pause = SpeechPause()
        var t: TimeInterval = 0
        var found: TimeInterval?
        for (db, seconds) in script {
            let end = t + seconds
            while t < end {
                pause.sample(rms: rms(db), at: t)
                if found == nil, pause.isQuiet(at: t) { found = t }
                t += 0.02
            }
        }
        return found
    }

    func testSilenceAfterSpeechOpensGateAroundHalfASecond() {
        // 1s of speech at -20 dB, then digital silence.
        let t = quietAt([(db: -20, seconds: 1.0), (db: -90, seconds: 2.0)])
        XCTAssertNotNil(t)
        if let t { XCTAssertEqual(t, 1.5, accuracy: 0.15) }
    }

    func testMidSentencePauseOf300msDoesNotOpenGate() {
        // speech, a 300 ms breath, more speech: never quiet.
        let t = quietAt([(db: -20, seconds: 0.8), (db: -90, seconds: 0.3), (db: -20, seconds: 0.8)])
        XCTAssertNil(t)
    }

    func testSteadyFanNoiseEscapesWithinAbout800ms() {
        // speech, then a steady fan at -38 dB (louder than the -45 floor
        // tracking gate): without escape the gate never opens.
        let t = quietAt([(db: -20, seconds: 1.0), (db: -38, seconds: 2.5)])
        XCTAssertNotNil(t, "steady fan noise must not hold the gate open")
        if let t { XCTAssertLessThan(t, 2.6) }
    }

    func testVariableNoiseDoesNotEscape() {
        // speech, then fluctuating noise in a wider band: no steady run, no
        // quiet (within the observed window).
        var pause = SpeechPause()
        var t: TimeInterval = 0
        for _ in 0..<50 { pause.sample(rms: rms(-20), at: t); t += 0.02 }
        var everQuiet = false
        var levels: [Float] = []
        for i in 0..<120 {
            let db: Float = i % 2 == 0 ? -36 : -43
            levels.append(db)
            pause.sample(rms: rms(db), at: t)
            if pause.isQuiet(at: t) { everQuiet = true }
            t += 0.02
        }
        XCTAssertFalse(everQuiet)
    }

    func testSpeechAfterEscapeStillRegisters() {
        // After the floor adopts a fan, louder speech must still reset quiet.
        var pause = SpeechPause()
        var t: TimeInterval = 0
        for _ in 0..<50 { pause.sample(rms: rms(-20), at: t); t += 0.02 }
        // fan escape
        for _ in 0..<100 { pause.sample(rms: rms(-38), at: t); t += 0.02 }
        // new speech on top of the fan environment
        for _ in 0..<30 { pause.sample(rms: rms(-24), at: t); t += 0.02 }
        XCTAssertFalse(pause.isQuiet(at: t))
    }
}
