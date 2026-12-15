import XCTest
@testable import DiveCore

final class ButtonSequenceTests: XCTestCase {
    private func button(_ name: String, _ x: Int) -> Label {
        Label(name, CGRect(x: x, y: 0, width: 30, height: 30), actionRole: "AXButton")
    }

    @MainActor
    func testSingleCommandPreviewsAndPressesTenButtonsInOrder() async throws {
        let names = ["1", "2", "3", "4", "Add", "5", "6", "7", "8", "Equals"]
        let controls = names.enumerated().map { button($0.element, $0.offset * 40) }
        let command = "Please press in order: " + names.joined(separator: ", ")
        guard case .pressInOrder(let list) = Intent.parse(command) else { return XCTFail() }
        let sequence = try ButtonSequence(list, in: controls)
        var events = [String]()
        try await sequence.run(initial: controls, observe: {
            events.append("check")
            return controls
        }, preview: { step, label in
            XCTAssertEqual(label.text, names[step - 1])
            events.append(label.text)
        }, click: { events.append($0.text) })
        XCTAssertEqual(events, names.flatMap { [$0, "check", $0] })
    }

    @MainActor
    func testPunctuationSurvivesPreviewConfirmationAndDispatch() async throws {
        let decimal = button(".", 0)
        let save = button("Save", 40)
        let controls = [decimal, save, button("Save...", 80)]
        let window = Window(pid: 1, id: 2, bounds: CGRect(x: 0, y: 0, width: 120, height: 40))
        for command in ["., Save", "Save, ."] {
            let sequence = try ButtonSequence(command, in: controls)
            var control = Control()
            let action = Action.click(sequence.buttons[0])
            XCTAssertTrue(control.stage(action, in: window, ticket: 0, now: 0))
            XCTAssertEqual(control.take(ticket: 0, in: window, labels: controls, now: 1,
                                        buttonSequence: sequence), action)
            var sent = [Label]()
            try await sequence.run(initial: controls, observe: { controls },
                                   preview: { _, _ in }, click: { sent.append($0) })
            XCTAssertEqual(sent, command.hasPrefix(".") ? [decimal, save] : [save, decimal])
        }
    }

    func testRejectsIncompleteAmbiguousOrNonButtonPlans() throws {
        let a = button("A", 0)
        let b = button("B", 40)
        for list in ["A", "A,,B", "A, C", String(repeating: "A,", count: 12) + "B"] {
            XCTAssertThrowsError(try ButtonSequence(list, in: [a, b]))
        }
        XCTAssertThrowsError(try ButtonSequence("A,B", in: [a, b, button("B", 80)]))
        XCTAssertThrowsError(try ButtonSequence("A,B", in: [a, b, button("C", 40)]))
        XCTAssertThrowsError(try ButtonSequence("A,B", in: [a, Label("B", b.rect)]))
        XCTAssertThrowsError(try ButtonSequence("A,B", in: [a, button("B!", 40)]))
        XCTAssertEqual(Intent.parse("Type Press in order: A, B"), .type("Press in order: A, B"))
    }

    @MainActor
    func testChecksAllButtonsAtConfirmationAndEachBeforeDispatch() async throws {
        let a = button("A", 0)
        let b = button("B", 40)
        let sequence = try ButtonSequence("A, B", in: [a, b])
        let moved = [a, button("B", 80)]
        for initial in [moved, [a, b]] {
            var sent = [Label]()
            do {
                try await sequence.run(initial: initial, observe: { sent.isEmpty ? [a, b] : moved },
                                       preview: { _, _ in }, click: { sent.append($0) })
                XCTFail("Dispatched a changed sequence")
            } catch {
                XCTAssertEqual(error as? WorkflowError, .expired)
            }
            XCTAssertEqual(sent, initial == moved ? [] : [a])
        }
    }

    @MainActor
    func testCancellationDuringReadDropsLateTarget() async throws {
        let controls = [button("A", 0), button("B", 40)]
        let sequence = try ButtonSequence("A, B", in: controls)
        let task = Task {
            try await sequence.run(initial: controls, observe: {
                withUnsafeCurrentTask { $0?.cancel() }
                return controls
            }, preview: { _, _ in }, click: { _ in XCTFail("Sent after cancellation") })
        }
        do {
            try await task.value
            XCTFail("Ignored cancellation")
        } catch is CancellationError {}
    }
}
