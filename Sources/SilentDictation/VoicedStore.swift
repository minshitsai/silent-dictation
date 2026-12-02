import Foundation

struct VoicedWord: Codable, Equatable {
    let text: String
    /// Seconds from the segment's `startedAtUptime`.
    let start: Double
    let duration: Double
}

struct VoicedSegment: Codable, Identifiable, Equatable {
    var id = UUID()
    var recordedAt = Date()
    let startedAtUptime: Double
    let endedAtUptime: Double
    let text: String
    let words: [VoicedWord]
    let sampleCount: Int
    let observedHz: Double
    let inputDevice: String?

    var seconds: Double { endedAtUptime - startedAtUptime }
}

/// Voiced segments and their motion, kept apart from `dataset.json`. Audio is never stored.
struct VoicedStore {
    static let motionMargin = 0.5

    let folder: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    static var defaultFolder: URL { DatasetStore.defaultFolder.appendingPathComponent("voiced", isDirectory: true) }

    init(folder: URL = Self.defaultFolder) {
        self.folder = folder
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    private var segmentsURL: URL { folder.appendingPathComponent("segments.jsonl") }
    private var motionFolder: URL { folder.appendingPathComponent("motion", isDirectory: true) }
    private func motionURL(_ id: UUID) -> URL { motionFolder.appendingPathComponent("\(id.uuidString).motion.json") }

    /// Writes the motion first so every listed segment has its motion file.
    func append(_ segment: VoicedSegment, motion: [MotionSample]) throws {
        for directory in [folder, motionFolder] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
        }
        try encoder.encode(motion).write(to: motionURL(segment.id), options: .atomic)
        var line = try encoder.encode(segment)
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: segmentsURL.path) {
            FileManager.default.createFile(atPath: segmentsURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forUpdating: segmentsURL)
        defer { try? handle.close() }
        // A line cut short by a crash must not swallow the next one.
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if handle.readData(ofLength: 1) != Data([0x0A]) { line.insert(0x0A, at: 0) }
        }
        try handle.write(contentsOf: line)
    }

    /// Unreadable lines, such as one cut short by a crash, are skipped.
    func segments() -> [VoicedSegment] {
        guard let data = try? Data(contentsOf: segmentsURL) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(VoicedSegment.self, from: $0) }
    }

    func readMotion(_ id: UUID) throws -> [MotionSample] {
        try decoder.decode([MotionSample].self, from: Data(contentsOf: motionURL(id)))
    }

    func deleteAll() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    static func slice(_ samples: [MotionSample], from start: Double, to end: Double) -> [MotionSample] {
        samples.filter { $0.timestamp >= start && $0.timestamp <= end }
    }
}
