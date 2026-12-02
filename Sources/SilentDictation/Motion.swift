import CoreMotion
import Foundation

struct MotionSample: Codable {
    let timestamp: Double
    let rotationX: Double
    let rotationY: Double
    let rotationZ: Double
    let accelerationX: Double
    let accelerationY: Double
    let accelerationZ: Double
    var values: [Double] {
        [rotationX, rotationY, rotationZ, accelerationX, accelerationY, accelerationZ]
    }

    static func rate(_ samples: [Self]) -> Double? {
        guard samples.count >= 2, let first = samples.first, let last = samples.last,
              last.timestamp > first.timestamp else { return nil }
        return Double(samples.count - 1) / (last.timestamp - first.timestamp)
    }
}

enum MotionState: Equatable {
    case checking
    case unavailable
    case permissionDenied
    case waiting
    case interrupted(String)
    case streaming(Double)

    var rate: Double? {
        if case let .streaming(rate) = self { return rate }
        return nil
    }

    var title: String {
        switch self {
        case .checking: return "正在檢查 AirPods 動作…"
        case .unavailable: return "無法使用 AirPods 動作"
        case .permissionDenied: return "動作權限未開啟"
        case .waiting: return "等待動作資料"
        case .interrupted: return "動作串流中斷"
        case let .streaming(rate): return String(format: "AirPods 串流中 · 實測 %.1f Hz", rate)
        }
    }

    var detail: String {
        switch self {
        case .checking: return "正在檢查耳機動作感測器。"
        case .unavailable: return "戴上 AirPods，並在控制中心連接到這台 Mac。"
        case .permissionDenied: return "請到「系統設定」>「隱私權與安全性」>「動作與健身」允許 Silent Dictation。"
        case .waiting: return "請保持 AirPods 戴在耳朵上；若仍沒有資料，請把它設為聲音輸出裝置。"
        case let .interrupted(reason): return reason
        case .streaming: return "旋轉速率與使用者加速度"
        }
    }
}

// The Core Motion callback, timer, and recording controls all run on the main queue.
final class MotionFeed {
    static let displaySeconds: Double = 3

    private let manager = CMHeadphoneMotionManager()
    private var timer: Timer?
    private var recentSamples: [MotionSample] = []
    private var lastArrival: TimeInterval?
    private var startedAt: TimeInterval = 0
    private var lastError: String?
    private(set) var samplesReceived = 0
    private(set) var lastSample: MotionSample?
    private(set) var state: MotionState = .checking
    private var stateHandlers: [(MotionState) -> Void] = []
    private var sampleHandlers: [(MotionSample) -> Void] = []

    func addStateHandler(_ handler: @escaping (MotionState) -> Void) { stateHandlers.append(handler) }
    func addSampleHandler(_ handler: @escaping (MotionSample) -> Void) { sampleHandlers.append(handler) }

    func displaySamples() -> [MotionSample] {
        guard state.rate != nil, let lastArrival,
              ProcessInfo.processInfo.systemUptime - lastArrival < 0.75 else { return [] }
        return recentSamples
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.check()
        }
        check()
    }

    func retry() {
        manager.stopDeviceMotionUpdates()
        resetStream()
        check()
    }

    private func resetStream() {
        recentSamples.removeAll(keepingCapacity: true)
        lastArrival = nil
        lastError = nil
    }

    private func publish(_ current: MotionState) {
        guard current != state else { return }
        state = current
        stateHandlers.forEach { $0(current) }
    }

    private func check() {
        let authorization = CMHeadphoneMotionManager.authorizationStatus()
        guard authorization != .denied, authorization != .restricted else {
            if manager.isDeviceMotionActive { manager.stopDeviceMotionUpdates() }
            resetStream()
            publish(.permissionDenied)
            return
        }
        guard manager.isDeviceMotionAvailable else {
            if manager.isDeviceMotionActive { manager.stopDeviceMotionUpdates() }
            resetStream()
            publish(.unavailable)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if !manager.isDeviceMotionActive || now - (lastArrival ?? startedAt) > 6 {
            manager.stopDeviceMotionUpdates()
            resetStream()
            startedAt = now
            manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
                self?.receive(motion, error: error)
            }
        }

        if let lastArrival, now - lastArrival < 1.5, let last = recentSamples.last,
           let index = recentSamples.firstIndex(where: { last.timestamp - $0.timestamp <= 2 }),
           last.timestamp - recentSamples[index].timestamp >= 0.35 {
            let rate = Double(recentSamples.count - 1 - index) / (last.timestamp - recentSamples[index].timestamp)
            publish(.streaming((rate * 10).rounded() / 10))
        } else if let lastError {
            publish(.interrupted(lastError))
        } else {
            publish(.waiting)
        }
    }

    private func receive(_ motion: CMDeviceMotion?, error: Error?) {
        if let error { lastError = error.localizedDescription }
        guard let motion else { return }
        let rotation = motion.rotationRate
        let acceleration = motion.userAcceleration
        let sample = MotionSample(timestamp: motion.timestamp, rotationX: rotation.x, rotationY: rotation.y,
                                  rotationZ: rotation.z, accelerationX: acceleration.x,
                                  accelerationY: acceleration.y, accelerationZ: acceleration.z)
        guard sample.timestamp.isFinite, sample.values.allSatisfy(\.isFinite) else { return }
        if let last = recentSamples.last, sample.timestamp <= last.timestamp { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastArrival, now - lastArrival >= 1.5 { recentSamples.removeAll(keepingCapacity: true) }
        lastArrival = now
        lastError = nil
        recentSamples.append(sample)
        let cutoff = sample.timestamp - Self.displaySeconds
        if let firstRecent = recentSamples.firstIndex(where: { $0.timestamp >= cutoff }), firstRecent > 0 {
            recentSamples.removeFirst(firstRecent)
        }
        samplesReceived += 1
        lastSample = sample
        sampleHandlers.forEach { $0(sample) }
    }

    deinit {
        timer?.invalidate()
        manager.stopDeviceMotionUpdates()
    }
}

func runMotionProbe(seconds: Double = 8) {
    let feed = MotionFeed()
    feed.start()
    let end = Date().addingTimeInterval(seconds)
    while Date() < end, feed.state.rate == nil {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    print(feed.state.title)
    print(feed.state.detail)
    print("Core Motion callbacks with valid samples: \(feed.samplesReceived)")
    if let sample = feed.lastSample, let json = try? JSONEncoder().encode(sample) {
        print(String(decoding: json, as: UTF8.self))
    }
}
