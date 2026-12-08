/// Decides from the microphone level whether someone is speaking (voice activation).
///
/// Opens as soon as a frame is above `threshold`. Closes only after the level has stayed below
/// `threshold - hysteresis` for `hold` seconds, so pauses between words and quiet word endings
/// don't cut the transmission. Levels between the two keep the current state.
struct VoiceActivityGate {
    /// dBFS a frame must exceed to open the gate.
    var threshold: Float = -35
    /// How far below the threshold the level must fall before the hold time starts.
    var hysteresis: Float = 6
    /// Seconds of quiet before the gate closes.
    var hold: Float = 0.3

    private(set) var isOpen = false
    private var quietTime: Float = 0

    /// Feeds the level of one frame of `seconds` length; returns whether the gate is open.
    mutating func process(level: Float, seconds: Float) -> Bool {
        if level > threshold {
            isOpen = true
            quietTime = 0
        } else if isOpen {
            if level < threshold - hysteresis {
                quietTime += seconds
                if quietTime >= hold - 0.001 { // margin: 15 × 0.02 s is just under 0.3 in Float
                    isOpen = false
                    quietTime = 0
                }
            } else {
                quietTime = 0 // in between: still speaking quietly
            }
        }
        return isOpen
    }

    mutating func reset() {
        isOpen = false
        quietTime = 0
    }
}
