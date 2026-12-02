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

struct UtteranceDetectorTests {
    private let quiet = 0.001
    private let loud = 0.1

    /// Feeds one RMS value per 20 ms frame from time 0 and returns the utterances found.
    private func run(_ levels: [Double]) -> [UtteranceDetector.Utterance] {
        var detector = UtteranceDetector()
        return levels.enumerated().compactMap { index, rms in
            detector.add(rms: rms, at: Double(index) * UtteranceDetector.frameSeconds)
        }
    }

    private func frames(_ seconds: Double) -> Int { Int((seconds / UtteranceDetector.frameSeconds).rounded()) }

    @Test func noiseOnlyFindsNothing() {
        let noise = (0..<frames(10)).map { quiet * (1 + 0.5 * sin(Double($0))) }
        #expect(run(noise).isEmpty)
    }

    @Test func oneUtteranceHasPreRollAndPostRoll() throws {
        let levels = Array(repeating: quiet, count: frames(2)) + Array(repeating: loud, count: frames(1.5))
            + Array(repeating: quiet, count: frames(2))
        let found = run(levels)
        let utterance = try #require(found.first)
        #expect(found.count == 1)
        #expect(abs(utterance.start - 1.7) < 0.001)
        #expect(abs(utterance.end - 3.8) < 0.001)
    }

    @Test func shortPausesStayInsideOneUtterance() {
        let word = Array(repeating: loud, count: frames(0.5))
        let pause = Array(repeating: quiet, count: frames(0.4))
        let levels = Array(repeating: quiet, count: frames(1)) + word + pause + word + Array(repeating: quiet, count: frames(1))
        #expect(run(levels).count == 1)
    }

    @Test func longUtteranceIsCutAtFifteenSeconds() throws {
        // Speech with a short breath every second, for 20 seconds.
        let breath = Array(repeating: loud, count: frames(0.9)) + Array(repeating: quiet, count: frames(0.1))
        let levels = Array(repeating: quiet, count: frames(1)) + Array(repeating: breath, count: 20).flatMap { $0 }
            + Array(repeating: quiet, count: frames(2))
        let found = run(levels)
        try #require(found.count == 2)
        #expect(abs(found[0].end - 16.2) < 0.001)
        #expect(abs(found[1].start - 15.7) < 0.001)
        #expect(abs(found[1].end - 21.2) < 0.001)
    }

    @Test func steadyLouderNoiseStopsAfterOneCut() {
        let levels = Array(repeating: quiet, count: frames(2)) + Array(repeating: loud, count: frames(60))
        #expect(run(levels).count == 1)
    }

    @Test func shortBlipIsDropped() {
        let levels = Array(repeating: quiet, count: frames(1)) + Array(repeating: loud, count: frames(0.4))
            + Array(repeating: quiet, count: frames(2))
        #expect(run(levels).isEmpty)
    }

    @Test func samplesAreFramedAcrossBuffers() throws {
        var detector = UtteranceDetector()
        let rate = Int(UtteranceDetector.sampleRate)
        let audio = [Float](repeating: 0.001, count: rate) + (0..<rate).map { Float(0.2 * sin(Double($0) * 0.3)) }
            + [Float](repeating: 0.001, count: rate)
        var found: [UtteranceDetector.Utterance] = []
        for start in stride(from: 0, to: audio.count, by: 1000) {
            let chunk = Array(audio[start..<min(audio.count, start + 1000)])
            found += detector.add(chunk, at: 50 + Double(start) / UtteranceDetector.sampleRate)
        }
        let utterance = try #require(found.first)
        #expect(found.count == 1)
        #expect(abs(utterance.start - 50.7) < 0.03)
        #expect(abs(utterance.end - 52.3) < 0.03)
    }
}

struct VoicedStoreTests {
    private func temporaryStore() -> VoicedStore {
        VoicedStore(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("voiced", isDirectory: true))
    }

    private func segment(_ text: String, start: Double = 100.5, end: Double = 101.5) -> VoicedSegment {
        VoicedSegment(startedAtUptime: start, endedAtUptime: end, text: text,
                      words: [VoicedWord(text: text, start: 0.2, duration: 0.6)],
                      sampleCount: 76, observedHz: 50, inputDevice: "測試麥克風")
    }

    @Test func motionSliceKeepsSamplesInsideTheWindow() {
        let samples = burst(channel: 0, duration: 3, start: 100)
        let slice = VoicedStore.slice(samples, from: 101, to: 102)
        #expect(slice.count == 51)
        #expect(slice.first?.timestamp == 101 && slice.last?.timestamp == 102)
        #expect(VoicedStore.slice(samples, from: 200, to: 201).isEmpty)
    }

    @Test func appendReadBackAndDeleteAll() throws {
        let store = temporaryStore()
        #expect(store.segments().isEmpty)
        let first = segment("我晚點回你")
        let second = segment("明天見", start: 103, end: 104)
        let motion = burst(channel: 1, duration: 2, start: 100)
        try store.append(first, motion: motion)
        try store.append(second, motion: [])
        let read = store.segments()
        #expect(read.map(\.id) == [first.id, second.id])
        #expect(read.first?.words == first.words && read.first?.inputDevice == "測試麥克風")
        #expect(try store.readMotion(first.id).map(\.timestamp) == motion.map(\.timestamp))
        let permissions = try FileManager.default.attributesOfItem(atPath: store.folder.path)[.posixPermissions] as? Int
        #expect(permissions == 0o700)
        try store.deleteAll()
        #expect(store.segments().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.folder.path))
    }

    @Test func transcriptsMatchPhrasesIgnoringPunctuationSpaceAndWidth() {
        let phrases = ["好，收到", "我晚點回你", "OK"].map { Phrase(text: $0) }
        #expect(VoicedComparison.phrase(for: "好收到", in: phrases)?.id == phrases[0].id)
        #expect(VoicedComparison.phrase(for: " 我晚點回你。", in: phrases)?.id == phrases[1].id)
        #expect(VoicedComparison.phrase(for: "ＯＫ！", in: phrases)?.id == phrases[2].id)
        #expect(VoicedComparison.phrase(for: "我晚點回", in: phrases) == nil)
    }

    @Test func matchingVoicedSegmentsBecomeSpokenItemsTrimmedToTheUtterance() throws {
        let store = temporaryStore()
        let phrases = [Phrase(text: "明天見")]
        try store.append(segment("明天見。"), motion: burst(channel: 0, duration: 2, start: 100))
        try store.append(segment("今天天氣很好"), motion: burst(channel: 0, duration: 2, start: 100))
        let items = VoicedComparison.voicedItems(phrases, store: store)
        let expected = try #require(Trace(VoicedStore.slice(burst(channel: 0, duration: 2, start: 100), from: 100.5, to: 101.5)))
        #expect(items.count == 1)
        #expect(items.first?.spoken == true && items.first?.phraseID == phrases[0].id)
        #expect(items.first.map { $0.trace.relativeMotion.distance(to: expected.relativeMotion) } == 0)
    }
}

struct VoicedStoreRecoveryTests {
    @Test func appendAfterACutShortLineKeepsTheNewSegment() throws {
        let store = VoicedStore(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true))
        let segment = VoicedSegment(startedAtUptime: 1, endedAtUptime: 2, text: "謝謝", words: [],
                                    sampleCount: 50, observedHz: 50, inputDevice: nil)
        try store.append(segment, motion: [])
        let url = store.folder.appendingPathComponent("segments.jsonl")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"id\":\"cut".utf8))
        try handle.close()
        let next = VoicedSegment(startedAtUptime: 3, endedAtUptime: 4, text: "確認", words: [],
                                 sampleCount: 50, observedHz: 50, inputDevice: nil)
        try store.append(next, motion: [])
        #expect(store.segments().map(\.text) == ["謝謝", "確認"])
    }
}
