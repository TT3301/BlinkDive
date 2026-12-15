import XCTest
@testable import BlinkDiveMobileCore

final class VoiceTurnEngineTests: XCTestCase {
    func testAPIEditKeepsCompletedTurnsWithoutSharingThemWithTheNextModel() {
        var engine = VoiceTurnEngine()
        _ = engine.submitTyped("First")
        _ = engine.receiveAnswer("Answer", forQuestion: "First", generation: engine.activeGeneration, speakReplies: false)
        _ = engine.submitTyped("Second")
        let generation = engine.activeGeneration
        XCTAssertEqual(engine.clearConversation(keepingHistory: true), [.cancelInFlightRequest])
        _ = engine.receiveAnswer("Late", forQuestion: "Second", generation: generation, speakReplies: false)
        _ = engine.clearConversation(keepingHistory: true)
        XCTAssertEqual(engine.messages.map(\.text), ["First", "Answer"])
        XCTAssertNil(engine.previousExchange)
        _ = engine.clearConversation()
        XCTAssertTrue(engine.messages.isEmpty)
    }

    func testReviewAndStopEndVoiceTurnAndRejectLateCallbacks() {
        var engine = VoiceTurnEngine()
        _ = engine.startOrInterrupt()
        _ = engine.finishUtterance("Find coffee in Maps")
        engine.awaitLocalReview()
        XCTAssertFalse(engine.isVoiceTurn)
        XCTAssertNil(engine.previousExchange)

        _ = engine.startOrInterrupt()
        _ = engine.finishUtterance("What time is it?")
        let oldTurn = engine.activeGeneration
        _ = engine.receiveAnswer("Noon", forQuestion: "What time is it?", generation: oldTurn, speakReplies: true)
        XCTAssertEqual(engine.stopAll(), [.stopSpeaking])
        XCTAssertFalse(engine.isVoiceTurn)
        XCTAssertEqual(engine.startOrInterrupt(), [.startListening])
        engine.updatePartialTranscript("Try again")
        XCTAssertEqual(engine.didFinishSpeaking(generation: oldTurn), [])
        engine.receiveError("Late error", generation: oldTurn)
        XCTAssertEqual(engine.liveTranscript, "Try again")
        XCTAssertEqual(engine.phase, .listening)
    }

    func testEditingShortcutKeepsTheReviewedName() throws {
        var engine = VoiceTurnEngine()
        for command in ["Run shortcut Home.", "运行快捷指令 回家。", "執行捷徑 回家！"] {
            _ = engine.startOrInterrupt()
            _ = engine.finishUtterance(command)
            engine.awaitLocalReview()
            let edited = try XCTUnwrap(engine.messages.last?.text)
            XCTAssertEqual(PhoneAction(edited), PhoneAction(command, spoken: true))
        }
        _ = engine.submitTyped("Run shortcut Home!")
        XCTAssertEqual(engine.messages.last?.text, "Run shortcut Home!")
    }

    func testRetryUsesLastSuccessfulExchangeOnlyAndStaysSilent() {
        var engine = VoiceTurnEngine()
        _ = engine.submitTyped("First")
        _ = engine.receiveAnswer("One", forQuestion: "First", generation: engine.activeGeneration, speakReplies: false)
        _ = engine.startOrInterrupt()
        _ = engine.finishUtterance("Second")
        let failedGeneration = engine.activeGeneration
        engine.receiveError("Offline", generation: failedGeneration)
        XCTAssertEqual(engine.failedQuestion, "Second")
        let retry = engine.retryFailedQuestion()
        XCTAssertEqual(retry, [.submitPrompt(text: "Second", previous: PairingExchange(question: "First", answer: "One"),
                                            generation: engine.activeGeneration)])
        XCTAssertEqual(engine.retryFailedQuestion(), [])
        XCTAssertFalse(engine.isVoiceTurn)
        engine.receiveError("Late failure", generation: failedGeneration)
        XCTAssertEqual(engine.phase, .thinking)
        XCTAssertEqual(engine.receiveAnswer("Two", forQuestion: "Second", generation: engine.activeGeneration, speakReplies: false), [])
        XCTAssertEqual(engine.messages.map(\.text), ["First", "One", "Second", "Two"])
        XCTAssertNil(engine.failedQuestion)
    }

    func testTypingNeverReopensMicrophoneAfterVoice() {
        var engine = VoiceTurnEngine()
        _ = engine.startOrInterrupt()
        let actions = engine.submitTyped("Hello")
        XCTAssertEqual(actions.first, .stopListening)
        XCTAssertFalse(engine.isVoiceTurn)
        let next = engine.receiveAnswer("Hi", forQuestion: "Hello",
                                        generation: engine.activeGeneration, speakReplies: false)
        XCTAssertTrue(next.isEmpty)
        XCTAssertEqual(engine.phase, .idle)
    }

    func testContinuousVoiceLoopAndBargeInInterruption() {
        var engine = VoiceTurnEngine(continuousListening: true)
        XCTAssertEqual(engine.phase, .idle)

        // Start listening
        let startActions = engine.startOrInterrupt()
        XCTAssertEqual(startActions, [.startListening])
        XCTAssertEqual(engine.phase, .listening)

        // Finish first utterance
        engine.updatePartialTranscript("What is the weather?")
        let submitActions = engine.finishUtterance("What is the weather?")
        XCTAssertEqual(engine.phase, .thinking)
        let gen1 = engine.activeGeneration
        XCTAssertEqual(submitActions, [
            .stopListening,
            .submitPrompt(text: "What is the weather?", previous: nil, generation: gen1)
        ])

        // Receive answer -> speaks reply
        let speakActions = engine.receiveAnswer(
            "It is 72 degrees and clear.",
            forQuestion: "What is the weather?",
            generation: gen1,
            speakReplies: true
        )
        XCTAssertEqual(engine.phase, .speaking)
        XCTAssertEqual(speakActions, [.speak(text: "It is 72 degrees and clear.", generation: gen1)])
        XCTAssertEqual(engine.previousExchange?.question, "What is the weather?")

        // User interrupts mid-speech (barge-in)!
        let interruptActions = engine.bargeIn()
        XCTAssertEqual(interruptActions, [.stopSpeaking, .startListening])
        XCTAssertEqual(engine.phase, .listening)
        XCTAssertNotEqual(engine.activeGeneration, gen1)

        // Late didFinishSpeaking for interrupted generation must be ignored.
        XCTAssertEqual(engine.didFinishSpeaking(generation: gen1), [])
        XCTAssertEqual(engine.phase, .listening)

        // Second turn finishes naturally -> auto-restarts listening in continuous mode.
        let submit2 = engine.finishUtterance("And tomorrow?")
        let gen2 = engine.activeGeneration
        XCTAssertEqual(submit2.last, .submitPrompt(
            text: "And tomorrow?",
            previous: PairingExchange(question: "What is the weather?", answer: "It is 72 degrees and clear."),
            generation: gen2
        ))

        _ = engine.receiveAnswer("Rain expected.", forQuestion: "And tomorrow?", generation: gen2, speakReplies: true)
        XCTAssertEqual(engine.phase, .speaking)

        let autoListen = engine.didFinishSpeaking(generation: gen2)
        XCTAssertEqual(autoListen, [.startListening])
        XCTAssertEqual(engine.phase, .listening)

        // Stop all returns to idle.
        let stopActions = engine.stopAll()
        XCTAssertEqual(stopActions, [.stopListening])
        XCTAssertEqual(engine.phase, .idle)
    }

    func testDropsStaleResponseWhenInterruptedWhileThinking() {
        var engine = VoiceTurnEngine(continuousListening: false)
        _ = engine.finishUtterance("First question")
        let staleGen = engine.activeGeneration

        let actions = engine.bargeIn()
        XCTAssertEqual(actions, [.cancelInFlightRequest, .startListening])

        let ignored = engine.receiveAnswer("Late answer", forQuestion: "First question", generation: staleGen, speakReplies: true)
        XCTAssertTrue(ignored.isEmpty)
        XCTAssertEqual(engine.phase, .listening)
    }
}
