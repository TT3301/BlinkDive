import Foundation

/// A stalled transcript alone cannot establish that the microphone is quiet.
/// Measures continuous quiet below the adaptive noise floor, and escapes when
/// a steady sound well below the speech peak (a fan, AC hum) would otherwise
/// hold the gate open forever: after three quarters of a second of unchanging
/// level the sound is the room, not the speaker, so the floor adopts it.
public struct SpeechPause {
    private var floorDB: Float = -60
    private var lastSample: TimeInterval?
    private var quietSince: TimeInterval?
    private var peakDB: Float = -120
    private var steadySince: TimeInterval?
    private var steadyLo: Float = -120
    private var steadyHi: Float = -120

    public init() {}

    /// Continuous quiet required before the gate opens. Matched to the energy
    /// hangover validated across freefall's speech fixtures, which shows no
    /// mid-sentence cutoffs at half a second; the transcript-stall timers
    /// upstream remain the mid-thought protection.
    public static let quietWindow: TimeInterval = 0.5

    /// Steady noise must hold this long, this far below the speech peak,
    /// before the floor adopts it.
    public static let escapeHold: TimeInterval = 0.75
    public static let escapeBelowPeak: Float = 10
    public static let escapeBand: Float = 6

    /// Whether the most recent audio chunks carry speech-level energy.
    /// Mid-word the speaker is always voiced in fluent speech; the leading
    /// action gate uses this to avoid firing on a truncated command while
    /// the user is still saying its next word.
    public private(set) var voicedNow = false

    public mutating func sample(rms: Float, at time: TimeInterval) {
        guard rms.isFinite, rms >= 0 else { quietSince = nil; voicedNow = false; return }
        let level = 20 * log10(max(rms, 0.00001))
        let gap = time - (lastSample ?? time)
        if gap < 0 || gap > 0.25 { quietSince = nil }
        lastSample = time
        // Follow quiet input, keeping loud syllables out of the noise estimate.
        if level < -45 {
            let weight = Float(min(1, max(0, gap) / 0.5))
            floorDB += weight * (max(-75, level) - floorDB)
        }
        let voiced = level > max(-60, floorDB + 10)
        voicedNow = voiced
        if voiced {
            quietSince = nil
            let wasPeak = level >= peakDB - SpeechPause.escapeBelowPeak
            peakDB = max(peakDB, level)
            if wasPeak {
                steadySince = nil
            } else {
                // Voiced but well below the loudest speech: either the tail of
                // a word or a steady noise. Only an unchanging level escapes.
                if let since = steadySince,
                   level >= steadyLo, level <= steadyHi {
                    if time - since >= SpeechPause.escapeHold {
                        floorDB = max(floorDB, steadyHi - SpeechPause.escapeBelowPeak + 10)
                        // The escape decision means this sound was the room all
                        // along, not the speaker — so quiet began when the
                        // steady run began (typically the end of the last
                        // syllable), not now. Backdating avoids charging the
                        // full quiet window again after the hold.
                        quietSince = quietSince.map { min($0, since) } ?? since
                        steadySince = nil
                        peakDB = -120
                    }
                } else {
                    steadySince = time
                    steadyLo = level - SpeechPause.escapeBand / 2
                    steadyHi = level + SpeechPause.escapeBand / 2
                }
            }
        } else {
            steadySince = nil
            if quietSince == nil {
                quietSince = time
                // Quiet established: the next utterance measures its own peak.
                peakDB = -120
            }
        }
    }

    public func isQuiet(at time: TimeInterval) -> Bool {
        guard let lastSample, let quietSince else { return false }
        return (0...0.25).contains(time - lastSample) && lastSample - quietSince >= SpeechPause.quietWindow
    }
}
