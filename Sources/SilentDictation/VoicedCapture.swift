import AVFoundation
import Speech

/// 16 kHz mono Float32, the format the detector and recognizer use.
let voicedAudioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: UtteranceDetector.sampleRate,
                                      channels: 1, interleaved: false)!

/// Converts one buffer; `converter` keeps resampling state between calls.
func convertToVoicedAudio(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> [Float] {
    let ratio = voicedAudioFormat.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
    guard let output = AVAudioPCMBuffer(pcmFormat: voicedAudioFormat, frameCapacity: capacity) else { return [] }
    var supplied = false
    converter.convert(to: output, error: nil) { _, status in
        if supplied {
            status.pointee = .noDataNow
            return nil
        }
        supplied = true
        status.pointee = .haveData
        return buffer
    }
    guard let channel = output.floatChannelData else { return [] }
    return Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
}

/// The default input device as 16 kHz mono, stamped with host uptime. Nothing is written to disk.
final class VoicedMicrophone {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    /// Called on the main queue with samples and the uptime of the first one.
    var onAudio: (([Float], Double) -> Void)?
    var onFailure: ((String) -> Void)?

    static var deviceName: String? { AVCaptureDevice.default(for: .audio)?.localizedName }

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: voicedAudioFormat) else {
            throw PrototypeError.message("找不到可用的麥克風。")
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, time in
            let samples = convertToVoicedAudio(buffer, with: converter)
            let start = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime)
                : ProcessInfo.processInfo.systemUptime - Double(buffer.frameLength) / format.sampleRate
            DispatchQueue.main.async { self?.onAudio?(samples, start) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        // Connecting or removing a headset changes the input format and stops the engine.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                          object: engine, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.stop()
            do { try self.start() } catch { self.onFailure?("麥克風切換後無法重新開啟。\(error.localizedDescription)") }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

struct Transcript {
    let text: String
    let words: [VoicedWord]
}

/// On-device Mandarin (Taiwan) recognition. It never falls back to Apple's servers.
final class VoicedTranscriber {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-TW"))

    var supportsOnDevice: Bool { recognizer?.supportsOnDeviceRecognition == true }

    static func authorize() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    /// Word times are seconds from the first sample.
    func transcribe(_ samples: [Float]) async throws -> Transcript {
        guard let recognizer, recognizer.supportsOnDeviceRecognition else {
            throw PrototypeError.message("這台 Mac 不支援本機中文（台灣）語音辨識。")
        }
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: voicedAudioFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData else { return Transcript(text: "", words: []) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel[0].update(from: $0.baseAddress!, count: samples.count) }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.append(buffer)
        request.endAudio()
        return try await withCheckedThrowingContinuation { continuation in
            var finished = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !finished else { return }
                if let result, result.isFinal {
                    finished = true
                    let words = result.bestTranscription.segments.map {
                        VoicedWord(text: $0.substring, start: $0.timestamp, duration: $0.duration)
                    }
                    continuation.resume(returning: Transcript(text: result.bestTranscription.formattedString, words: words))
                } else if let error {
                    finished = true
                    // 1110 is "no speech detected": an empty transcript, not a failure.
                    let nsError = error as NSError
                    if nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1110 {
                        continuation.resume(returning: Transcript(text: "", words: []))
                    } else {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }
}

/// Runs an audio file through the detector and recognizer the collector uses, and prints each segment.
@MainActor
func runVoicedSelfTest(path: String) -> Int32 {
    var status: Int32 = 1
    var done = false
    Task {
        defer { done = true }
        do {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                  let converter = AVAudioConverter(from: file.processingFormat, to: voicedAudioFormat) else {
                throw PrototypeError.message("無法讀取音訊格式。")
            }
            try file.read(into: buffer)
            // A second of silence lets the detector close the last utterance.
            let audio = convertToVoicedAudio(buffer, with: converter) + [Float](repeating: 0, count: Int(UtteranceDetector.sampleRate))
            var detector = UtteranceDetector()
            let utterances = detector.add(audio, at: 0)
            print("音訊 \(String(format: "%.2f", Double(audio.count) / UtteranceDetector.sampleRate)) 秒 · 找到 \(utterances.count) 段")
            guard await VoicedTranscriber.authorize() else {
                throw PrototypeError.message("沒有語音辨識權限：系統設定 > 隱私權與安全性 > 語音辨識。")
            }
            let transcriber = VoicedTranscriber()
            print("本機辨識：\(transcriber.supportsOnDevice ? "支援" : "不支援")")
            for utterance in utterances {
                let first = max(0, Int(utterance.start * UtteranceDetector.sampleRate))
                let last = min(audio.count, Int(utterance.end * UtteranceDetector.sampleRate))
                let transcript = try await transcriber.transcribe(Array(audio[first..<last]))
                let words = transcript.words.map { String(format: "%@@%.2f+%.2f", $0.text, $0.start, $0.duration) }
                print(String(format: "%.2f-%.2f\t", utterance.start, utterance.end) + transcript.text + "\t" + words.joined(separator: " "))
            }
            status = 0
        } catch {
            print("自我測試失敗：\(error.localizedDescription)")
        }
    }
    while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    return status
}
