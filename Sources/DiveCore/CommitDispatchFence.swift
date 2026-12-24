import Foundation

/// A user's final Save/Apply/Submit is an at-most-once operation.
/// Dispatch proves neither delivery nor completion; a failure after the
/// boundary must be resolved by readback, not another attempted commit.
public struct CommitDispatchFence:Equatable,Sendable {
    public enum State:Equatable,Sendable {case notAttempted, attempted, confirmed}
    public private(set) var state:State = .notAttempted
    public init() {}
    public mutating func begin()->Bool {
        guard state == .notAttempted else{return false}
        state = .attempted
        return true
    }
    @discardableResult public mutating func confirm(observed:Bool)->Bool {
        guard state == .attempted,observed else{return false}
        state = .confirmed
        return true
    }
    public var mayDispatch:Bool {state == .notAttempted}
}
