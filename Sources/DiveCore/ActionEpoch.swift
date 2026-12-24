/// Snapshot of user-control ownership when a desktop mutation starts.
/// A pause permanently expires the in-flight action, even when the user resumes.
public struct ActionEpoch: Equatable, Sendable {
    public let generation: Int
    public init(_ generation: Int) { self.generation = generation }
    public func allowsMutation(currentGeneration: Int, paused: Bool, cancelled: Bool = false) -> Bool {
        !cancelled && !paused && currentGeneration == generation
    }
}
