import XCTest
@testable import DiveCore

final class FollowTests: XCTestCase {
    let first = Label("Target", CGRect(x: 1, y: 1, width: 50, height: 30))
    let second = Label("Target", CGRect(x: 150, y: 1, width: 50, height: 30))

    func testFollowRequiresExplicitDuration() throws {
        XCTAssertEqual(Intent.parse("Please follow Target for 60 seconds."), .follow("Target", seconds: 60))
        XCTAssertEqual(Intent.parse("Follow Start Now for 1 second"), .follow("Start Now", seconds: 1))
        XCTAssertNotEqual(Intent.parse("Follow Target for 61 seconds"), .follow("Target", seconds: 61))
        XCTAssertThrowsError(try Follow(initial: first, seconds: 0))
        XCTAssertThrowsError(try Follow(initial: first, seconds: 61))
    }

    @MainActor
    func testStationaryTransientAndDuplicateTargets() async throws {
        let tracker = try Follow(initial: first, seconds: 1)
        var frames = [[first], [first], [second], [], [second], [second], [second], [first, second]]
        var clicks = [Label]()
        do {
            _ = try await tracker.run(first: first, observe: {
                guard !frames.isEmpty else { throw WorkflowError.expired }
                return frames.removeFirst()
            }, click: { clicks.append($0) }, progress: { _ in })
            XCTFail("Ambiguous target accepted")
        } catch let error as WorkflowError {
            XCTAssertEqual(error, .ambiguous)
            XCTAssertEqual(clicks, [first, second])
        }
    }

    @MainActor
    func testAdjacentCellsAllowSharedEdgeButRejectOverlap() async throws {
        let tracker = try Follow(initial: first, seconds: 1)
        let touching = Label("Target", first.rect.offsetBy(dx: first.rect.width, dy: 0))
        let overlapping = Label("Target", touching.rect.offsetBy(dx: -1, dy: 0))
        var frames = [[overlapping], [overlapping], [touching], [touching]]
        var sent = [Label]()
        do {
            _ = try await tracker.run(first: first, observe: {
                guard !frames.isEmpty else { throw CancellationError() }
                return frames.removeFirst()
            }, click: { sent.append($0) }, progress: { _ in })
            XCTFail("The scripted interruption should cancel the run")
        } catch is CancellationError {
            XCTAssertEqual(sent, [first, touching])
        }
    }

    @MainActor
    func testStableDistinctStreamFramesAuthorizeARepeatClick() async throws {
        let tracker = try Follow(initial: first, seconds: 1)
        var clicks = [Label]()
        var confirmations = 0
        var reads = 0
        do {
            _ = try await tracker.run(first: first, observe: {
                confirmations += 1
                return [self.second]
            }, click: { clicks.append($0) }, progress: { _ in }, lookForChange: {
                reads += 1
                if reads == 4 { throw CancellationError() }
                return [self.second]
            })
            XCTFail("Expected the scripted interruption")
        } catch is CancellationError {
            XCTAssertEqual(clicks, [first, second])
            XCTAssertEqual(confirmations, 0)
        }
    }

    @MainActor
    func testOneStreamFrameCannotAuthorizeARepeatClick() async throws {
        let tracker = try Follow(initial: first, seconds: 1)
        var clicks = [Label]()
        var reads = 0
        do {
            _ = try await tracker.run(first: first, observe: {
                XCTFail("A fresh screenshot should not be needed while frames are streaming")
                return [self.second]
            }, click: { clicks.append($0) }, progress: { _ in }, lookForChange: {
                reads += 1
                if reads == 6 { throw CancellationError() }
                return reads == 1 ? [self.second] : nil
            })
            XCTFail("Expected the scripted interruption")
        } catch is CancellationError {
            XCTAssertEqual(clicks, [first])
        }
    }

    @MainActor
    func testStopDuringSecondRead() async throws {
        let tracker = try Follow(initial: first, seconds: 1)
        var clicks = [Label]()
        var reads = 0
        let task = Task { @MainActor in
            try await tracker.run(first: first, observe: {
                reads += 1
                if reads == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return [second]
            }, click: { clicks.append($0) }, progress: { _ in })
        }
        do {
            _ = try await task.value
            XCTFail("Follow ignored cancellation")
        } catch is CancellationError {
            XCTAssertEqual(clicks, [first])
        }
    }
}
