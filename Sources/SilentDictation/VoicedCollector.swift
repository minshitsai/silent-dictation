import AVFoundation
import Foundation

/// While enabled, labels AirPods motion with on-device transcripts of what the wearer says aloud.
@MainActor
final class VoicedCollector: ObservableObject {
    enum Status: Equatable {
        case off, starting, listening, noMotion, needsMicrophone, needsSpeech, unsupported
        case failed(String)

        var text: String {
            switch self {
            case .off: return "已關閉"
            case .starting: return "正在啟動…"
            case .listening: return "收集中"
            case .noMotion: return "AirPods 動作未連線，暫停儲存"
            case .needsMicrophone: return "需要麥克風權限：系統設定 > 隱私權與安全性 > 麥克風"
            case .needsSpeech: return "需要語音辨識權限：系統設定 > 隱私權與安全性 > 語音辨識"
            case .unsupported: return "這台 Mac 不支援本機中文（台灣）語音辨識"
            case let .failed(message): return message
            }
        }
    }

    static let enabledKey = "voicedCollectionEnabled"
    static let motionSeconds = 60.0
    static let audioSeconds = 20.0
    static let recentLimit = 3

    @Published private(set) var enabled = false
    @Published private(set) var status: Status = .off
    @Published private(set) var isCollecting = false
    @Published private(set) var segmentCount = 0
    @Published private(set) var seconds = 0.0
    @Published private(set) var recent: [String] = []

    private let feed: MotionFeed
    private let store: VoicedStore
    private let microphone = VoicedMicrophone()
    private let transcriber = VoicedTranscriber()
    private var detector = UtteranceDetector()
    private var motion: [MotionSample] = []
    private var audio: [Float] = []
    private var audioStart = 0.0
    private var activity: NSObjectProtocol?
    private var transcribing: Task<Void, Never>?
    /// Bumped by deleteAll so segments heard before it are not saved after it.
    private var generation = 0

    init(feed: MotionFeed, store: VoicedStore = VoicedStore()) {
        self.feed = feed
        self.store = store
        reloadTotals()
        feed.addSampleHandler { [weak self] sample in self?.receive(sample) }
        feed.addStateHandler { [weak self] _ in self?.refreshStatus() }
        microphone.onAudio = { [weak self] samples, start in self?.hear(samples, at: start) }
        microphone.onFailure = { [weak self] message in
            self?.stopCapture()
            self?.status = .failed(message)
        }
        feed.start()
        if UserDefaults.standard.bool(forKey: Self.enabledKey) { setEnabled(true) }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        guard on else {
            stopCapture()
            status = .off
            return
        }
        guard !isCollecting else { return }
        status = .starting
        Task { await startCapture() }
    }

    private func startCapture() async {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { return fail(.needsMicrophone) }
        guard await VoicedTranscriber.authorize() else { return fail(.needsSpeech) }
        guard transcriber.supportsOnDevice else { return fail(.unsupported) }
        guard enabled, !isCollecting else { return }
        do {
            try microphone.start()
        } catch {
            return fail(.failed("無法開啟麥克風。\(error.localizedDescription)"))
        }
        isCollecting = true
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "背景收集出聲資料")
        refreshStatus()
    }

    private func fail(_ reason: Status) {
        if enabled { status = reason }
    }

    private func stopCapture() {
        microphone.stop()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        isCollecting = false
        detector = UtteranceDetector()
        audio = []
        motion = []
    }

    private func refreshStatus() {
        guard isCollecting else { return }
        status = feed.state.rate == nil ? .noMotion : .listening
    }

    func deleteAll() {
        generation += 1
        audio = []
        detector = UtteranceDetector()
        do {
            try store.deleteAll()
        } catch {
            status = .failed("無法刪除出聲資料。\(error.localizedDescription)")
        }
        reloadTotals()
    }

    private func reloadTotals() {
        let segments = store.segments()
        segmentCount = segments.count
        seconds = segments.reduce(0) { $0 + $1.seconds }
        recent = segments.suffix(Self.recentLimit).reversed().map(\.text)
    }

    private func receive(_ sample: MotionSample) {
        guard isCollecting else { return }
        motion.append(sample)
        if let first = motion.firstIndex(where: { $0.timestamp >= sample.timestamp - Self.motionSeconds }), first > 0 {
            motion.removeFirst(first)
        }
    }

    private func hear(_ samples: [Float], at start: Double) {
        guard isCollecting else { return }
        // A gap or overlap means the stream restarted; times would no longer line up with sample positions.
        if abs(start - (audioStart + Double(audio.count) / UtteranceDetector.sampleRate)) > 0.1 {
            audio = []
            audioStart = start
            detector = UtteranceDetector()
        }
        audio += samples
        let excess = audio.count - Int(Self.audioSeconds * UtteranceDetector.sampleRate)
        if excess > 0 {
            audio.removeFirst(excess)
            audioStart += Double(excess) / UtteranceDetector.sampleRate
        }
        detector.add(samples, at: start).forEach(keep)
    }

    private func keep(_ utterance: UtteranceDetector.Utterance) {
        let window = VoicedStore.slice(motion, from: utterance.start - VoicedStore.motionMargin,
                                       to: utterance.end + VoicedStore.motionMargin)
        guard feed.state.rate != nil else {
            status = .noMotion
            return
        }
        // Word times count from the utterance start, so its audio must still be in the ring.
        let first = Int((utterance.start - audioStart) * UtteranceDetector.sampleRate)
        let last = min(audio.count, Int((utterance.end - audioStart) * UtteranceDetector.sampleRate))
        guard window.count >= 8, let hz = MotionSample.rate(window), first >= 0, first < last else { return }
        let clip = Array(audio[first..<last])
        let device = VoicedMicrophone.deviceName
        let previous = transcribing
        let heardIn = generation
        transcribing = Task {
            await previous?.value
            await save(clip, utterance: utterance, motion: window, hz: hz, device: device, heardIn: heardIn)
        }
    }

    private func save(_ clip: [Float], utterance: UtteranceDetector.Utterance, motion: [MotionSample],
                      hz: Double, device: String?, heardIn: Int) async {
        do {
            let transcript = try await transcriber.transcribe(clip)
            let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isCollecting, heardIn == generation, !text.isEmpty else { return }
            let segment = VoicedSegment(startedAtUptime: utterance.start, endedAtUptime: utterance.end, text: text,
                                        words: transcript.words, sampleCount: motion.count, observedHz: hz,
                                        inputDevice: device)
            try store.append(segment, motion: motion)
            reloadTotals()
            refreshStatus()
        } catch {
            if isCollecting { status = .failed("有一段沒有存下來。\(error.localizedDescription)") }
        }
    }
}
