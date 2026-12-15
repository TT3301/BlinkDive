import Foundation

/// A stalled transcript alone cannot establish that the microphone is quiet.
public struct SpeechPause {
    private var floorDB: Float = -60
    private var lastSample: TimeInterval?
    private var quietSince: TimeInterval?

    public init() {}

    public mutating func sample(rms: Float, at time: TimeInterval) {
        guard rms.isFinite, rms >= 0 else { quietSince = nil; return }
        let level = 20 * log10(max(rms, 0.00001))
        let gap = time - (lastSample ?? time)
        if gap < 0 || gap > 0.25 { quietSince = nil }
        lastSample = time
        // Follow quiet input, keeping loud syllables out of the noise estimate.
        if level < -45 {
            let weight = Float(min(1, max(0, gap) / 0.5))
            floorDB += weight * (max(-75, level) - floorDB)
        }
        if level > max(-60, floorDB + 10) {
            quietSince = nil
        } else if quietSince == nil {
            quietSince = time
        }
    }

    public func isQuiet(at time: TimeInterval) -> Bool {
        guard let lastSample, let quietSince else { return false }
        return (0...0.25).contains(time - lastSample) && lastSample - quietSince >= 0.7
    }
}
