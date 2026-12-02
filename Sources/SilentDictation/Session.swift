import Foundation

enum Section: String, CaseIterable, Identifiable {
    case collect = "收集"
    case practice = "試用"
    case evaluate = "評估"
    var id: Self { self }
}

enum Prompt {
    case phrase(Phrase, Slot)
    case control(Int)
    case practice
    case evaluation(UUID, Int, Trial)

    var title: String {
        switch self {
        case let .phrase(phrase, _): return phrase.text
        case let .control(index): return Dataset.trainingControls[index].title
        case .practice: return "任選一句"
        case let .evaluation(_, _, trial): return trial.title
        }
    }

    var modeTitle: String {
        switch self {
        case .control: return "動作對照組"
        case let .evaluation(_, _, trial) where trial.control != nil: return "動作對照組"
        default: return "無聲默念"
        }
    }

    var instruction: String {
        switch self {
        case .phrase: return "用嘴唇和下巴做出字形，不要發出聲音。"
        case let .control(index): return Dataset.trainingControls[index].instruction
        case .practice: return "無聲默念一句已訓練的句子。"
        case let .evaluation(_, _, trial):
            return trial.control?.instruction ?? "無聲默念畫面上的句子一次。"
        }
    }
}

private struct Capture {
    let id: UUID
    let prompt: Prompt
    let startedAt: Date
    let startedAtUptime: Double
    var samples: [MotionSample] = []
}

@MainActor
final class Session: ObservableObject {
    @Published private(set) var dataset = Dataset()
    @Published private(set) var motion: MotionState = .checking
    @Published private(set) var model: ModelBundle?
    @Published private(set) var evaluationModel: ModelBundle?
    @Published private(set) var loadingError: String?
    @Published private(set) var message: String?
    @Published private(set) var recordingAt: Date?
    @Published private(set) var isTraining = false
    @Published private(set) var isLoadingModel = false
    @Published private(set) var practiceResult: Prediction?
    private var practiceTakeID: UUID?
    @Published private(set) var selectedSlot: Slot?
    @Published private(set) var selectedControl: Int?
    @Published var section: Section = .collect

    let store: DatasetStore
    private let feed = MotionFeed()
    private var capture: Capture?
    private var autoStop: Timer?

    init(store: DatasetStore = DatasetStore()) {
        self.store = store
        do {
            dataset = try store.load()
            moveToNextCollection()
            loadModels()
        } catch {
            loadingError = "無法開啟本機資料集。\(error.localizedDescription)"
        }
    }

    func start() {
        feed.onState = { [weak self] state in
            guard let self else { return }
            self.motion = state
            if state.rate == nil, self.capture != nil {
                self.cancelRecording("AirPods 動作串流中斷。請重新連線後重錄這一次。")
            }
        }
        feed.onSample = { [weak self] sample in self?.capture?.samples.append(sample) }
        feed.start()
    }

    /// Opening a model rebuilds its classifier, so it happens off the main thread while collection stays usable.
    private func loadModels() {
        let modelID = dataset.modelID
        let evaluationID = activeEvaluation?.modelID
        let launchTakes = dataset.trainingTakes.map(\.id)
        guard modelID != nil || evaluationID != nil else { return }
        isLoadingModel = true
        let fileStore = store
        Task {
            let (loaded, evaluation) = await Task.detached(priority: .userInitiated) {
                let loaded = modelID.flatMap { try? fileStore.readModel($0) }
                return (loaded, evaluationID == modelID ? loaded : evaluationID.flatMap { try? fileStore.readModel($0) })
            }.value
            model = loaded
            evaluationModel = evaluation
            isLoadingModel = false
            // A model saved by an older version, or before the takes found at launch, is retrained from the stored takes.
            // Takes recorded while loading only make the model stale the usual way.
            guard modelID != nil, loaded?.trainingIDs != launchTakes else { return }
            if isBusy { message = "模型需要重新訓練，錄製結束後請按「訓練」。" } else { train() }
        }
    }

    func retryMotion() { feed.retry() }

    func displayMotion() -> [MotionSample] { feed.displaySamples() }

    // Only the latest round can be active; an older unfinished round stays abandoned.
    var activeEvaluation: Evaluation? { dataset.evaluations.last.flatMap { $0.finished ? nil : $0 } }
    var latestEvaluation: Evaluation? { dataset.evaluations.last }
    var currentModel: ModelBundle? {
        guard let model, model.trainingIDs == dataset.trainingTakes.map(\.id) else { return nil }
        return model
    }
    var canEvaluate: Bool { currentModel?.phrases.count == dataset.phrases.count }
    var isBusy: Bool { recordingAt != nil || isTraining }
    var takeCount: Int { dataset.phrases.reduce(0) { $0 + dataset.takeCount(for: $1.id) } }
    var controlCount: Int { Dataset.trainingControls.indices.filter { dataset.trainingControl($0) != nil }.count }
    var trainedPhraseCount: Int { dataset.phrases.filter { dataset.takeCount(for: $0.id) > 0 }.count }
    var canTrain: Bool { trainedPhraseCount >= 2 && !isBusy && !isLoadingModel && loadingError == nil }

    var prompt: Prompt? {
        switch section {
        case .collect:
            if let selectedSlot, let phrase = dataset.phrases.first(where: { $0.id == selectedSlot.phraseID }) {
                return .phrase(phrase, selectedSlot)
            }
            if let selectedControl { return .control(selectedControl) }
            return nil
        case .practice: return currentModel == nil ? nil : .practice
        case .evaluate:
            guard evaluationModel != nil, let evaluation = activeEvaluation else { return nil }
            let index = evaluation.results.count
            return .evaluation(evaluation.id, index, evaluation.trials[index])
        }
    }

    var canRecord: Bool {
        if recordingAt != nil { return true }
        return prompt != nil && !isBusy && loadingError == nil && motion.rate != nil
    }

    func selectPhrase(_ phraseID: UUID) {
        let index = (1...Dataset.rounds).first {
            dataset.take(in: Slot(phraseID: phraseID, index: $0)) == nil
        } ?? 1
        selectSlot(Slot(phraseID: phraseID, index: index))
    }

    func selectSlot(_ slot: Slot) {
        guard !isBusy else { return }
        selectedControl = nil
        selectedSlot = slot
        message = nil
    }

    func selectControl(_ index: Int) {
        guard !isBusy else { return }
        selectedSlot = nil
        selectedControl = index
        message = nil
    }

    func moveToNextCollection() {
        switch dataset.nextStep {
        case let .slot(slot): selectSlot(slot)
        case let .control(index): selectControl(index)
        case nil: selectedSlot = nil; selectedControl = nil
        }
    }

    func savePhrases(_ drafts: [Phrase]) throws {
        guard !isBusy else { return }
        try commit(dataset.revisingPhrases(drafts))
        moveToNextCollection()
    }

    func toggleRecording() {
        if capture != nil { finishRecording(); return }
        guard let prompt, canRecord else { return }
        message = nil
        practiceResult = nil
        practiceTakeID = nil
        let startedAt = Date()
        capture = Capture(id: UUID(), prompt: prompt, startedAt: startedAt,
                          startedAtUptime: ProcessInfo.processInfo.systemUptime)
        recordingAt = startedAt
        autoStop = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finishRecording() }
        }
    }

    private func endRecording() -> Capture? {
        let previous = capture
        capture = nil
        recordingAt = nil
        autoStop?.invalidate()
        autoStop = nil
        return previous
    }

    func cancelRecording(_ reason: String = "已取消這一次錄製。準備好後按空白鍵重試。") {
        guard let recording = endRecording() else { return }
        store.removeUncommittedFiles(recording.id)
        message = reason
    }

    private func finishRecording() {
        let stopUptime = ProcessInfo.processInfo.systemUptime
        guard let recording = endRecording() else { return }
        guard let hz = MotionSample.rate(recording.samples), let trace = Trace(recording.samples) else {
            message = "連續動作資料太少。請至少錄半秒後再試一次。"
            return
        }
        do {
            let take = makeTake(recording, stopUptime: stopUptime, hz: hz)
            try store.writeMotion(recording.samples, id: take.id)
            try save(take, trace: trace, prompt: recording.prompt)
        } catch {
            store.removeUncommittedFiles(recording.id)
            message = error.localizedDescription
        }
    }

    private func makeTake(_ capture: Capture, stopUptime: Double, hz: Double) -> Take {
        var phrase: Phrase?
        var control: Control?
        var slotIndex: Int?
        var controlIndex: Int?
        var evaluationID: UUID?
        var evaluationIndex: Int?
        let kind: TakeKind
        switch capture.prompt {
        case let .phrase(selectedPhrase, slot):
            kind = .silent
            phrase = selectedPhrase
            slotIndex = slot.index
        case let .control(index):
            kind = .trainingControl
            control = Dataset.trainingControls[index]
            controlIndex = index
        case .practice:
            kind = .practice
        case let .evaluation(id, index, trial):
            kind = .evaluation
            phrase = trial.phrase
            control = trial.control
            evaluationID = id
            evaluationIndex = index
        }
        return Take(id: capture.id, kind: kind, phraseID: phrase?.id, label: phrase?.text,
                    slotIndex: slotIndex, control: control, controlIndex: controlIndex,
                    evaluationID: evaluationID, evaluationIndex: evaluationIndex, recordedAt: capture.startedAt,
                    startedAtUptime: capture.startedAtUptime, stoppedAtUptime: stopUptime,
                    sampleCount: capture.samples.count, observedHz: hz)
    }

    private func save(_ take: Take, trace: Trace, prompt: Prompt) throws {
        var updated = dataset
        switch prompt {
        case let .phrase(_, slot):
            if let prior = dataset.take(in: slot), let index = updated.takes.firstIndex(where: { $0.id == prior.id }) {
                updated.takes[index].supersededBy = take.id
            }
        case let .control(index):
            if let prior = dataset.trainingControl(index), let position = updated.takes.firstIndex(where: { $0.id == prior.id }) {
                updated.takes[position].supersededBy = take.id
            }
        case let .evaluation(id, index, _):
            guard let model = evaluationModel, let position = updated.evaluations.firstIndex(where: { $0.id == id }),
                  updated.evaluations[position].results.count == index else {
                throw PrototypeError.message("評估找不到對應的模型與題目。")
            }
            updated.evaluations[position].results.append(TrialResult(takeID: take.id, prediction: model.predict(trace)))
        case .practice: break
        }
        updated.takes.append(take)
        try commit(updated)

        switch prompt {
        case .phrase, .control: moveToNextCollection()
        case .practice:
            practiceResult = currentModel?.predict(trace) ?? .unsure
            practiceTakeID = take.id
        case .evaluation: break
        }
    }

    /// Keeps the last practice take as a training example of `phraseID` and retrains.
    func confirmPractice(_ phraseID: UUID) {
        guard canTrain, practiceResult != nil, let id = practiceTakeID,
              let phrase = dataset.phrases.first(where: { $0.id == phraseID }),
              let index = dataset.takes.firstIndex(where: { $0.id == id }) else { return }
        var updated = dataset
        updated.takes[index].confirmedPhraseID = phraseID
        do {
            try commit(updated)
            train(done: "已把這次加入「\(phrase.text)」並重新訓練。")
        } catch {
            message = error.localizedDescription
        }
    }

    func train(done: String? = nil) {
        guard canTrain else { return }
        isTraining = true
        practiceResult = nil
        practiceTakeID = nil
        message = nil
        let snapshot = dataset
        let fileStore = store
        Task {
            defer { isTraining = false }
            do {
                let trained = try await Task.detached(priority: .userInitiated) {
                    let result = try ModelBundle.train(dataset: snapshot, store: fileStore)
                    try fileStore.writeModel(result)
                    return result
                }.value
                var updated = dataset
                updated.modelID = trained.id
                try commit(updated)
                model = trained
                message = done ?? "已用 \(trained.phrases.count) 句訓練模型。"
            } catch {
                message = "訓練失敗。\(error.localizedDescription)"
            }
        }
    }

    /// A round whose saved model cannot be opened can be abandoned.
    var canBeginEvaluation: Bool { canEvaluate && !isBusy && !isLoadingModel && (activeEvaluation == nil || evaluationModel == nil) }

    func beginEvaluation() {
        guard canBeginEvaluation, let currentModel else { return }
        var updated = dataset
        updated.evaluations.append(Evaluation(modelID: currentModel.id, trials: dataset.evaluationTrials()))
        do {
            try commit(updated)
            evaluationModel = currentModel
            section = .evaluate
            message = nil
        } catch {
            message = "無法開始評估。\(error.localizedDescription)"
        }
    }

    private func commit(_ updated: Dataset) throws {
        try store.save(updated)
        dataset = updated
    }
}
