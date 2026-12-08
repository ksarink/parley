import Foundation

/// Automatic gain control for the microphone, like desktop Mumble's: quiet voices are boosted
/// towards a target level, loud ones are never clipped.
///
/// The gain only adapts while someone is speaking (level clearly above the tracked noise
/// floor), so silence and background noise don't drive it up. It rises slowly, and falls fast
/// whenever a frame would clip.
struct AutomaticGain {
    /// Speech RMS level to aim for, in dBFS.
    static let targetLevel: Float = -16
    /// Most boost ever applied.
    static let maxGain: Float = 30
    /// How fast the gain may rise, per second of speech.
    private static let riseRate: Float = 10
    /// Frames this far above the noise floor count as speech.
    private static let speechMargin: Float = 9
    private static let peakLimit: Float = 0.9

    /// Current gain in dB.
    private(set) var gain: Float = 0
    private(set) var noiseFloor: Float = -60

    /// Applies the gain to one frame in place, then adapts it. `seconds` is the frame duration.
    mutating func process(_ samples: inout [Float], seconds: Float) {
        guard !samples.isEmpty else { return }
        var sumOfSquares: Float = 0
        var peak: Float = 0
        for sample in samples {
            sumOfSquares += sample * sample
            peak = max(peak, abs(sample))
        }
        let level = sumOfSquares > 0 ? max(-100, 10 * log10(sumOfSquares / Float(samples.count))) : -100

        // Noise floor: follows quiet frames quickly, creeps up slowly during long sounds.
        if level < noiseFloor {
            noiseFloor += (level - noiseFloor) * 0.3
        } else {
            noiseFloor += 1 * seconds
        }

        let previousGain = gain
        if level > noiseFloor + Self.speechMargin, level > -65 {
            let wanted = min(Self.maxGain, max(0, Self.targetLevel - level))
            if wanted > gain {
                gain = min(wanted, gain + Self.riseRate * seconds)
            } else {
                gain += (wanted - gain) * 0.5
            }
        }
        // Never clip: cap the gain at what this frame's peak allows.
        if peak > 0 {
            let headroom = 20 * log10(Self.peakLimit / peak)
            gain = min(gain, max(0, headroom))
        }

        // Ramp up from the previous gain across the frame to avoid clicks; go down at once so
        // the frame doesn't clip.
        let start = pow(10, min(previousGain, gain) / 20)
        let end = pow(10, gain / 20)
        let step = (end - start) / Float(samples.count)
        for index in samples.indices {
            let value = samples[index] * (start + step * Float(index))
            samples[index] = min(1, max(-1, value))
        }
    }
}
