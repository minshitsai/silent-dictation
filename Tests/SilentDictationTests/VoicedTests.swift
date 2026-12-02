import Foundation
@testable import SilentDictation
import Testing

/// A sine burst on one motion channel, sampled at 50 Hz from uptime `start`.
func burst(channel: Int?, amplitude: Double = 0.07, duration: Double = 1.5, start: Double = 100) -> [MotionSample] {
    let steps = Int(duration * 50)
    return (0...steps).map { index in
        let progress = Double(index) / Double(steps)
        let value = amplitude * sin(progress * 4 * .pi) * sin(progress * .pi)
        let axis = (0..<6).map { $0 == channel ? value : 0 }
        return MotionSample(timestamp: start + Double(index) / 50,
                            rotationX: axis[0], rotationY: axis[1], rotationZ: axis[2],
                            accelerationX: axis[3], accelerationY: axis[4], accelerationZ: axis[5])
    }
}

struct VoicedComparisonTests {
    @Test func spokenTemplatesRankSilentTakesAndPairsAreGrouped() throws {
        let phrases = [UUID(), UUID()]
        var items: [VoicedComparison.Item] = []
        for (channel, phrase) in phrases.enumerated() {
            for slot in 1...2 {
                for spoken in [true, false] {
                    let trace = try #require(Trace(burst(channel: channel, amplitude: spoken ? 0.14 : 0.07)))
                    items.append(.init(spoken: spoken, phraseID: phrase, slotIndex: slot, trace: trace))
                }
            }
        }
        let report = VoicedComparison.run(items)
        #expect(report.spokenCount == 4 && report.silentCount == 4)
        #expect(report.distances[.silentSameSilent]?.count == 2)
        #expect(report.distances[.spokenSameSpoken]?.count == 2)
        #expect(report.distances[.spokenSameSilent]?.count == 8)
        #expect(report.distances[.silentOtherSilent]?.count == 4)
        #expect(report.distances[.spokenOtherSilent]?.count == 8)
        let ratio = try #require(report.magnitudeRatio)
        #expect(abs(ratio - 2) < 0.01)
        #expect(report.crossModal.trials == 4 && report.crossModal.top1 == 4)
        #expect(report.baseline.trials == 4 && report.baseline.top1 == 4)
    }
}
