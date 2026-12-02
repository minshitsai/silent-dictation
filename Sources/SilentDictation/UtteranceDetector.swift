import Foundation

/// Finds utterances in 16 kHz mono audio by frame loudness against an adaptive noise floor.
struct UtteranceDetector {
    static let sampleRate = 16_000.0
    static let frameLength = 320
    static let frameSeconds = Double(frameLength) / sampleRate
    static let marginDB = 12.0
    static let onsetSeconds = 0.2
    static let endSilenceSeconds = 0.7
    static let preRollSeconds = 0.3
    /// Trailing quiet after the last loud frame; the recognizer drops a final syllable without it.
    static let postRollSeconds = 0.3
    static let minimumSeconds = 0.6
    static let maximumSeconds = 15.0
    /// Keeps digital silence from making any faint sound count as speech.
    static let quietestFloorDB = -70.0

    struct Utterance: Equatable {
        /// Host uptime seconds, including the pre-roll and post-roll.
        let start: Double
        let end: Double
    }

    private var floorDB: Double?
    private var onset: Double?
    private var speaking = false
    private var lastLoudEnd = 0.0
    private var quietestDB = Double.infinity
    private var remainder: [Float] = []
    private var remainderStart = 0.0

    /// Frames `samples` that begin at `start` and returns the utterances they end.
    mutating func add(_ samples: [Float], at start: Double) -> [Utterance] {
        if remainder.isEmpty { remainderStart = start }
        remainder += samples
        var found: [Utterance] = []
        var offset = 0
        while remainder.count - offset >= Self.frameLength {
            let frame = remainder[offset..<offset + Self.frameLength]
            let rms = (frame.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(Self.frameLength)).squareRoot()
            if let utterance = add(rms: rms, at: remainderStart + Double(offset) / Self.sampleRate) {
                found.append(utterance)
            }
            offset += Self.frameLength
        }
        remainder.removeFirst(offset)
        remainderStart += Double(offset) / Self.sampleRate
        return found
    }

    /// Takes one frame's RMS and its start time; returns an utterance when one ends.
    mutating func add(rms: Double, at time: Double) -> Utterance? {
        let level = 20 * log10(max(rms, 1e-7))
        let floor = floorDB ?? level
        let loud = level > max(floor, Self.quietestFloorDB) + Self.marginDB
        let frameEnd = time + Self.frameSeconds

        if speaking, let onset {
            if loud { lastLoudEnd = frameEnd }
            quietestDB = min(quietestDB, level)
            if frameEnd - onset >= Self.maximumSeconds {
                // Steady noise louder than the floor would otherwise be cut into 15 s segments forever.
                floorDB = max(floor, quietestDB)
                return finish(onset: onset)
            }
            if !loud, frameEnd - lastLoudEnd >= Self.endSilenceSeconds { return finish(onset: onset) }
            return nil
        }
        guard loud else {
            onset = nil
            // Falls quickly and rises slowly so short sounds barely move it.
            floorDB = floor + (level - floor) * (level < floor ? 0.3 : 0.005)
            return nil
        }
        if floorDB == nil { floorDB = level }
        let start = onset ?? time
        onset = start
        lastLoudEnd = frameEnd
        if frameEnd - start >= Self.onsetSeconds - 1e-9 { speaking = true }
        return nil
    }

    private mutating func finish(onset: Double) -> Utterance? {
        speaking = false
        self.onset = nil
        quietestDB = .infinity
        guard lastLoudEnd - onset >= Self.minimumSeconds else { return nil }
        return Utterance(start: onset - Self.preRollSeconds, end: lastLoudEnd + Self.postRollSeconds)
    }
}
