import AppKit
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
    case dictation

    var title: String {
        switch self {
        case let .phrase(phrase, _): return phrase.text
        case let .control(index): return Dataset.trainingControls[index].title
        case .practice: return "任選一句"
        case let .evaluation(_, _, trial): return trial.title
        case .dictation: return "無聲聽寫"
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
        case .dictation: return "無聲默念一句已訓練的句子，再按一次 \(GlobalHotKey.label) 把它貼到最前面的 App。"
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
    @Published private(set) var practiceResult: Prediction?
    private var practiceTakeID: UUID?
    @Published private(set) var selectedSlot: Slot?
    @Published private(set) var selectedControl: Int?
    @Published var section: Section = .collect

    let store: DatasetStore
    private let feed = MotionFeed()
    private var capture: Capture?
    private var autoStop: Timer?
    private var hotKey: GlobalHotKey?
    private var activity: NSObjectProtocol?

    init(store: DatasetStore = DatasetStore()) {
        self.store = store
        do {
            dataset = try store.load()
            if let id = dataset.modelID { model = try? store.readModel(id) }
            if let evaluation = activeEvaluation {
                evaluationModel = try? store.readModel(evaluation.modelID)
            }
            moveToNextCollection()
        } catch {
            loadingError = "無法開啟本機資料集。\(error.localizedDescription)"
        }
    }

    func start() {
        feed.onState = { [weak self] state in
            guard let self else { return }
            self.motion = state
            if state.rate == nil, self.capture != nil {
                if self.isDictating { NSApp.requestUserAttention(.informationalRequest) }
                self.cancelRecording("AirPods 動作串流中斷。請重新連線後重錄這一次。")
            }
        }
        feed.onSample = { [weak self] sample in self?.capture?.samples.append(sample) }
        feed.start()
        if hotKey == nil {
            do {
                hotKey = try GlobalHotKey { [weak self] in
                    Task { @MainActor in self?.toggleDictation() }
                }
                // App Nap would throttle the motion watchdog and paste timers while another app is frontmost.
                activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Global dictation hotkey")
            } catch {
                message = error.localizedDescription
            }
        }
        // A model saved by an older version, or before the latest takes, is retrained from the stored takes.
        if dataset.modelID != nil && currentModel == nil { train() }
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
    var isDictating: Bool {
        if case .dictation? = capture?.prompt { return true }
        return false
    }
    var takeCount: Int { dataset.phrases.reduce(0) { $0 + dataset.takeCount(for: $1.id) } }
    var controlCount: Int { Dataset.trainingControls.indices.filter { dataset.trainingControl($0) != nil }.count }
    var trainedPhraseCount: Int { dataset.phrases.filter { dataset.takeCount(for: $0.id) > 0 }.count }
    var canTrain: Bool { trainedPhraseCount >= 2 && !isBusy && loadingError == nil }

    var prompt: Prompt? {
        switch section {
        case .collect:
            if let selectedSlot, let phrase = dataset.phrases.first(where: { $0.id == selectedSlot.phraseID }) {
                return .phrase(phrase, selectedSlot)
            }
            if let selectedControl { return .control(selectedControl) }
            return nil
        case .practice:
            if isDictating { return .dictation }
            return currentModel == nil ? nil : .practice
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
        guard !isBusy else { throw PrototypeError.message("請先結束目前的錄製再儲存。") }
        try commit(dataset.revisingPhrases(drafts))
        moveToNextCollection()
    }

    func toggleRecording() {
        if capture != nil { finishRecording(); return }
        guard let prompt, canRecord else { return }
        begin(prompt)
    }

    func toggleDictation() {
        if capture != nil {
            if isDictating { finishRecording() }
            return
        }
        if let reason = dictationBlocker() {
            message = reason
            NSApp.requestUserAttention(.informationalRequest)
            return
        }
        section = .practice
        begin(.dictation)
        // The app never plays sounds, so the Dock badge is the cue that a hotkey take is running.
        NSApp.dockTile.badgeLabel = "●"
    }

    private func dictationBlocker() -> String? {
        if loadingError != nil { return "無法開啟本機資料集，不能聽寫。" }
        if isTraining { return "訓練完成後再聽寫。" }
        if currentModel == nil { return "請先訓練模型再聽寫。" }
        if motion.rate == nil { return "AirPods 動作開始串流後才能聽寫。" }
        if !TextInserter.ensureTrusted() { return TextInserter.permissionMessage }
        return nil
    }

    private func begin(_ prompt: Prompt) {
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
        NSApp.dockTile.badgeLabel = nil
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
            if case .dictation = recording.prompt { NSApp.requestUserAttention(.informationalRequest) }
            message = "連續動作資料太少。請至少錄半秒後再試一次。"
            return
        }
        do {
            let take = makeTake(recording, stopUptime: stopUptime, hz: hz)
            try store.writeMotion(recording.samples, id: take.id)
            try save(take, trace: trace, prompt: recording.prompt)
        } catch {
            if case .dictation = recording.prompt { NSApp.requestUserAttention(.informationalRequest) }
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
        case .practice, .dictation:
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
        case .practice, .dictation: break
        }
        updated.takes.append(take)
        try commit(updated)

        switch prompt {
        case .phrase, .control: moveToNextCollection()
        case .practice:
            practiceResult = currentModel?.predict(trace) ?? .unsure
            practiceTakeID = take.id
        case .dictation:
            let result = currentModel?.predict(trace) ?? .unsure
            practiceResult = result
            practiceTakeID = take.id
            if let text = result.insertableText {
                if !NSApp.isActive { TextInserter.insert(text) }
            } else {
                message = result.phraseID == nil ? "未貼上 · 不確定" : "未貼上 · 最可能是「\(result.text)」"
                NSApp.requestUserAttention(.informationalRequest)
            }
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
    var canBeginEvaluation: Bool { canEvaluate && !isBusy && (activeEvaluation == nil || evaluationModel == nil) }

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
