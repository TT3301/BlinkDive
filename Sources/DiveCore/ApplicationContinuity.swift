/// Retain the last verified application even during a temporary missing
/// foreground observation. Only a successful explicit switch or observed
/// user takeover can rebind the workflow to another process.
public struct ApplicationContinuity: Sendable {
    public private(set) var expectedPID: Int32?
    public init(_ initialPID: Int32?) { expectedPID = initialPID }
    public mutating func authorizeTransition(to pid: Int32?) { expectedPID = pid }
    public mutating func accept(_ observed: Int32?, userTakeover: Bool = false) -> Bool {
        guard let observed else { return true } // absence is not permission to rebind
        if userTakeover || expectedPID == nil {
            expectedPID = observed
            return true
        }
        return expectedPID == observed
    }
}
