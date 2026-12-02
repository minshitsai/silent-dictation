import Foundation

struct Phrase: Codable, Identifiable {
    var id = UUID()
    var text: String
}

enum TakeKind: String, Codable {
    // `spoken` takes come from datasets recorded before collection became silent-only. They load but never train.
    case spoken, silent, trainingControl, evaluation, practice
}

enum Control: String, Codable {
    case idle, head
    var title: String { self == .idle ? "保持不動" : "自然轉頭" }
    var instruction: String {
        self == .idle ? "嘴巴與頭部放鬆，維持約兩秒。"
            : "輕輕轉頭、點頭或四處看，維持約兩秒。"
    }
}

struct Slot: Hashable, Codable {
    let phraseID: UUID
    let index: Int
}

struct Take: Codable, Identifiable {
    let id: UUID
    let kind: TakeKind
    let phraseID: UUID?
    let label: String?
    let slotIndex: Int?
    let control: Control?
    let controlIndex: Int?
    let evaluationID: UUID?
    let evaluationIndex: Int?
    let recordedAt: Date
    let startedAtUptime: Double
    let stoppedAtUptime: Double
    let sampleCount: Int
    let observedHz: Double
    var supersededBy: UUID?
    /// The phrase the user confirmed for a practice take; such a take then trains.
    var confirmedPhraseID: UUID? = nil
    // Spoken-take details from older datasets, kept so saving does not drop them.
    var audioStartedAtUptime: Double? = nil
    var transcript: String? = nil
    var transcriptionError: String? = nil

    private enum CodingKeys: String, CodingKey {
        // Existing dataset files store the slot index as `pairIndex`.
        case slotIndex = "pairIndex"
        case id, kind, phraseID, label, control, controlIndex, evaluationID, evaluationIndex, recordedAt
        case startedAtUptime, stoppedAtUptime, sampleCount, observedHz, supersededBy, confirmedPhraseID
        case audioStartedAtUptime, transcript, transcriptionError
    }
}

struct Trial: Codable {
    let phrase: Phrase?
    let control: Control?
    var title: String { phrase?.text ?? control?.title ?? "" }
}

struct TrialResult: Codable {
    let takeID: UUID
    let prediction: Prediction

    init(takeID: UUID, prediction: Prediction) {
        self.takeID = takeID
        self.prediction = prediction
    }

    private enum CodingKeys: String, CodingKey { case takeID, prediction, combined }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        takeID = try container.decode(UUID.self, forKey: .takeID)
        // Older rounds scored a spoken-only and a combined model; the combined one is the current model's ancestor.
        prediction = try container.decodeIfPresent(Prediction.self, forKey: .prediction)
            ?? container.decode(Prediction.self, forKey: .combined)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(takeID, forKey: .takeID)
        try container.encode(prediction, forKey: .prediction)
    }
}

struct Evaluation: Codable, Identifiable {
    var id = UUID()
    var startedAt = Date()
    let modelID: UUID
    let trials: [Trial]
    var results: [TrialResult] = []
    var finished: Bool { results.count == trials.count }
}

struct Dataset: Codable {
    /// Collection goal per phrase; accuracy stops rising after about four rounds. Takes from earlier, longer goals still train.
    static let rounds = 5
    // Training needs at least two phrases.
    static let phraseMinimum = 2
    static let phraseLimit = 50
    static let phraseLength = 40
    static let shortList = 10
    static let evaluationControls: [Control] = [.idle, .head, .idle, .head]
    // The first four keep the original controls so existing datasets stay valid.
    static let trainingControls: [Control] = [.idle, .head, .idle, .head] + Array(repeating: .idle, count: rounds - 2)
    private static let idleControls = trainingControls.indices.filter { trainingControls[$0] == .idle }
    static let headControls = trainingControls.indices.filter { trainingControls[$0] == .head }

    /// The control index of the idle take that ends `round`.
    static func idleControl(round: Int) -> Int { idleControls[round - 1] }

    /// The round an idle control ends.
    static func round(ofControl index: Int) -> Int? { idleControls.firstIndex(of: index).map { $0 + 1 } }
    static let defaultPhrases = [
        "好，收到", "我晚點回你", "開會中", "謝謝", "等一下", "沒問題", "我在路上", "再說一次", "不用了", "我知道了",
        "確認", "取消", "送出", "復原", "下一個", "返回", "打電話給我", "辛苦了", "對不起", "明天見"
    ]

    var phrases = defaultPhrases.map { Phrase(text: $0) }
    var takes: [Take] = []
    var evaluations: [Evaluation] = []
    var modelID: UUID?

    /// Applies edited phrases. A phrase keeps its ID and takes only while its text is unchanged.
    func revisingPhrases(_ drafts: [Phrase]) throws -> Dataset {
        let revised = drafts.map { Phrase(id: $0.id, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let keys = revised.map { $0.text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current) }
        guard (Self.phraseMinimum...Self.phraseLimit).contains(revised.count),
              revised.allSatisfy({ (1...Self.phraseLength).contains($0.text.count) }),
              Set(keys).count == keys.count else {
            throw PrototypeError.message("請輸入 \(Self.phraseMinimum) 到 \(Self.phraseLimit) 句不重複的句子，每句 1 到 \(Self.phraseLength) 個字。")
        }
        var updated = self
        updated.phrases = revised.map { draft in
            phrases.first { $0.id == draft.id && $0.text == draft.text } ?? Phrase(text: draft.text)
        }
        return updated
    }

    func take(in slot: Slot) -> Take? {
        takes.first {
            $0.supersededBy == nil && $0.kind == .silent &&
            $0.phraseID == slot.phraseID && $0.slotIndex == slot.index
        }
    }

    func takeCount(for phraseID: UUID) -> Int {
        (1...Self.rounds).filter { take(in: Slot(phraseID: phraseID, index: $0)) != nil }.count
    }

    enum Step: Equatable {
        case slot(Slot)
        case control(Int)
    }

    /// Round by round: one take of every phrase, then the round's idle control, with the head controls after round one.
    /// Controls of rounds recorded back to back (as before interleaving) come after the last round.
    var nextStep: Step? {
        for round in 1...Self.rounds {
            if let phrase = phrases.first(where: { take(in: Slot(phraseID: $0.id, index: round)) == nil }) {
                return .slot(Slot(phraseID: phrase.id, index: round))
            }
            guard isInterleaved(round), round == Self.rounds || roundTakes(round + 1).isEmpty else { continue }
            let due = [Self.idleControl(round: round)] + (round == 1 ? Self.headControls : [])
            if let index = due.first(where: { trainingControl($0) == nil }) { return .control(index) }
        }
        return nextControl.map(Step.control)
    }

    var nextControl: Int? {
        Self.trainingControls.indices.first { trainingControl($0) == nil }
    }

    private func roundTakes(_ round: Int) -> [Take] {
        phrases.compactMap { take(in: Slot(phraseID: $0.id, index: round)) }
    }

    /// When each of the round's slots was first recorded, so redoing a take does not move it.
    private func firstRecorded(_ round: Int) -> [Date] {
        phrases.compactMap { phrase in
            takes.filter { $0.kind == .silent && $0.phraseID == phrase.id && $0.slotIndex == round }.map(\.recordedAt).min()
        }
    }

    private func isInterleaved(_ round: Int) -> Bool {
        guard round > 1, let first = firstRecorded(round).min(), let previous = firstRecorded(round - 1).max() else { return true }
        return first > previous
    }

    func trainingControl(_ index: Int) -> Take? {
        takes.first {
            $0.kind == .trainingControl && $0.controlIndex == index && $0.supersededBy == nil
        }
    }

    /// Every live silent take, confirmed practice take, and control, including rounds and controls beyond the current goal.
    var trainingTakes: [Take] {
        let live = takes.filter { $0.supersededBy == nil }
        let silent = phrases.flatMap { phrase in
            live.filter { $0.kind == .silent && $0.phraseID == phrase.id && $0.slotIndex != nil }
                .sorted { ($0.slotIndex ?? 0) < ($1.slotIndex ?? 0) }
                + live.filter { $0.kind == .practice && $0.confirmedPhraseID == phrase.id }
        }
        let controls = live.filter { $0.kind == .trainingControl && $0.controlIndex != nil }
            .sorted { ($0.controlIndex ?? 0) < ($1.controlIndex ?? 0) }
        return silent + controls
    }

    func evaluationTrials() -> [Trial] {
        let repeats = phrases.count <= Self.shortList ? 2 : 1
        let phraseTrials = phrases.flatMap { Array(repeating: Trial(phrase: $0, control: nil), count: repeats) }
        return (phraseTrials + Self.evaluationControls.map { Trial(phrase: nil, control: $0) }).shuffled()
    }
}

struct DatasetStore {
    let folder: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Silent Dictation", isDirectory: true)
    }

    init(folder: URL = Self.defaultFolder) {
        self.folder = folder
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    var exists: Bool { FileManager.default.fileExists(atPath: manifest.path) }

    func load() throws -> Dataset {
        try ensureFolders()
        if !exists {
            let dataset = Dataset()
            try save(dataset)
            return dataset
        }
        return try decoder.decode(Dataset.self, from: Data(contentsOf: manifest))
    }

    func save(_ dataset: Dataset) throws {
        try encoder.encode(dataset).write(to: manifest, options: .atomic)
    }

    private func motionURL(_ id: UUID) -> URL { recordings.appendingPathComponent("\(id.uuidString).motion.json") }
    private func modelURL(_ id: UUID) -> URL { models.appendingPathComponent("\(id.uuidString).json") }

    func writeMotion(_ samples: [MotionSample], id: UUID) throws {
        try encoder.encode(samples).write(to: motionURL(id), options: .atomic)
    }

    func readMotion(_ id: UUID) throws -> [MotionSample] {
        try decoder.decode([MotionSample].self, from: Data(contentsOf: motionURL(id)))
    }

    func writeModel(_ model: ModelBundle) throws {
        try encoder.encode(model).write(to: modelURL(model.id), options: .atomic)
    }

    func readModel(_ id: UUID) throws -> ModelBundle {
        let model = try decoder.decode(ModelBundle.self, from: Data(contentsOf: modelURL(id)))
        guard model.version == ModelBundle.currentVersion else { throw PrototypeError.message("模型版本已過期。") }
        return model
    }

    func removeUncommittedFiles(_ id: UUID) {
        try? FileManager.default.removeItem(at: motionURL(id))
    }

    private var manifest: URL { folder.appendingPathComponent("dataset.json") }
    private var recordings: URL { folder.appendingPathComponent("recordings", isDirectory: true) }
    private var models: URL { folder.appendingPathComponent("models", isDirectory: true) }

    private func ensureFolders() throws {
        for directory in [folder, recordings, models] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
        }
    }
}

enum PrototypeError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case let .message(message): return message
        }
    }
}
