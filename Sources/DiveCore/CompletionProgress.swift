/// Delivery is not completion. A failed, pending or unverified last
/// mutation cannot be treated as successful merely because a planner says done.
public struct CompletionProgress: Sendable, Equatable {
    public private(set) var verifiedCount = 0
    public private(set) var lastActionUnverified = false
    public init() {}
    public mutating func beganAction() { lastActionUnverified = true }
    public mutating func verified(_ finalStatePending: Bool = false) {
        verifiedCount += 1
        lastActionUnverified = finalStatePending
    }
    public mutating func reset() { self = Self() }
    public func mayAcceptPlannerDone(requiresIndependentFinalState: Bool) -> Bool {
        !requiresIndependentFinalState && verifiedCount > 0 && !lastActionUnverified
    }
}
