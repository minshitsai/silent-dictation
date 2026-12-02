import Foundation
@testable import SilentDictation
import Testing

struct PrototypeTests {
    @Test func timeWarpMatchesDifferentTempoAndRejectsControls() throws {
        let first = UUID()
        let second = UUID()
        let reference = try #require(Trace(motion(0, duration: 1.3)))
        let newTempo = try #require(Trace(motion(0, duration: 2.1, warp: 1.35)))
        let other = try #require(Trace(motion(1, duration: 1.45)))
        let idle = try #require(Trace(motion(nil, duration: 1.5)))
        let classifier = MotionClassifier([
            Example(label: first, slotIndex: 1, trace: reference),
            Example(label: second, slotIndex: 1, trace: other),
            Example(label: nil, slotIndex: nil, trace: idle)
        ])
        #expect(reference.shape.distance(to: newTempo.shape) < reference.shape.distance(to: other.shape))
        #expect(classifier.match(newTempo)?.ranked.first == first)
        #expect(classifier.match(idle) == nil)
    }

    @Test func closePhrasesReturnTentativeGuessWhileControlsAreRejected() throws {
        let first = UUID()
        let second = UUID()
        let phrase = try #require(Trace(motion(0, duration: 1.5)))
        let idle = try #require(Trace(motion(nil, duration: 1.5)))
        let head = try #require(Trace(motion(0, duration: 1.5, amplitude: 0.7)))
        let classifier = MotionClassifier([
            Example(label: first, slotIndex: 1, trace: phrase),
            Example(label: second, slotIndex: 1, trace: phrase),
            Example(label: nil, slotIndex: nil, trace: idle, control: .idle),
            Example(label: nil, slotIndex: nil, trace: head, control: .head)
        ])
        let match = try #require(classifier.match(phrase))
        #expect(match.tentative)
        #expect(Set(match.ranked) == Set([first, second]))
        #expect(classifier.match(idle) == nil)
        #expect(classifier.match(head) == nil)
    }

    @Test func predictionRanksTopThreeCandidates() throws {
        let phrases = (1...4).map { Phrase(text: "句子\($0)") }
        let shapes = [(0, 4.0), (0, 3.0), (0, 2.0), (0, 6.0)]
        var examples = try zip(phrases, shapes).map { phrase, shape in
            Example(label: phrase.id, slotIndex: 1,
                    trace: try #require(Trace(motion(shape.0, duration: 1.5, cycles: shape.1))))
        }
        let idle = try #require(Trace(motion(nil, duration: 1.5)))
        examples.append(Example(label: nil, slotIndex: nil, trace: idle, control: .idle))
        let model = ModelBundle(phrases: phrases, trainingIDs: [], classifier: MotionClassifier(examples))

        let query = try #require(Trace(motion(0, duration: 1.9, warp: 1.2)))
        let prediction = model.predict(query)
        let byDistance = examples.prefix(phrases.count).sorted {
            query.shape.distance(to: $0.trace.shape) < query.shape.distance(to: $1.trace.shape)
        }
        #expect(prediction.candidates.map(\.id) == byDistance.prefix(MotionClassifier.candidateLimit).compactMap(\.label))
        #expect(prediction.candidates.count == MotionClassifier.candidateLimit)
        #expect(prediction.phraseID == phrases[0].id)
        #expect(Set(prediction.candidates.map(\.id)).count == MotionClassifier.candidateLimit)
        #expect(model.predict(idle).candidates.isEmpty)
        #expect(model.predict(nil).candidates.isEmpty)
    }

    @Test func candidatesOutsideTheMatchGatesAreDropped() throws {
        let near = UUID()
        let far = UUID()
        var examples: [Example] = []
        for slot in 1...2 {
            examples.append(Example(label: near, slotIndex: slot, trace: try #require(Trace(motion(0, duration: 1.5)))))
            examples.append(Example(label: far, slotIndex: slot, trace: try #require(Trace(motion(1, duration: 1.5)))))
        }
        let classifier = MotionClassifier(examples)
        let query = try #require(Trace(motion(0, duration: 1.6, warp: 1.1)))
        #expect(query.shape.distance(to: examples[1].trace.shape) > classifier.maxDistance)
        #expect(classifier.match(query)?.ranked == [near])
    }

    @Test func oneRestlessIdleTakeDoesNotRemoveTheIdleGate() throws {
        let phrase = UUID()
        var examples = try (1...3).map { slot in
            Example(label: phrase, slotIndex: slot, trace: try #require(Trace(motion(0, duration: 1.5, warp: 1 + 0.1 * Double(slot)))))
        }
        for amplitude in [0.002, 0.003, 0.004, 0.2] {
            let trace = try #require(Trace(motion(2, duration: 1.5, amplitude: amplitude, cycles: 7)))
            examples.append(Example(label: nil, slotIndex: nil, trace: trace, control: .idle))
        }
        let classifier = MotionClassifier(examples)
        #expect(classifier.calibration.minimumMagnitude != nil)
        #expect(classifier.match(try #require(Trace(motion(0, duration: 1.5, amplitude: 0.004)))) == nil)
        #expect(classifier.match(try #require(Trace(motion(0, duration: 1.6, warp: 1.15))))?.ranked == [phrase])
    }

    @Test func modelOfAnOlderVersionIsNotLoaded() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DatasetStore(folder: folder)
        _ = try store.load()
        let trace = try #require(Trace(motion(0, duration: 1.5)))
        var model = ModelBundle(phrases: [], trainingIDs: [],
                                classifier: MotionClassifier([Example(label: UUID(), slotIndex: 1, trace: trace)]))
        try store.writeModel(model)
        #expect(throws: Never.self) { try store.readModel(model.id) }
        model.version -= 1
        try store.writeModel(model)
        #expect(throws: PrototypeError.self) { try store.readModel(model.id) }

        // A version 2 file holds 40-step traces, which must be refused before they are read.
        let file = folder.appendingPathComponent("models/\(model.id.uuidString).json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var classifier = try #require(json["classifier"] as? [String: Any])
        classifier["examples"] = [["label": UUID().uuidString, "slotIndex": 1, "trace": ["values": Array(repeating: 0.0, count: 240)]]]
        json["classifier"] = classifier
        json["version"] = 2
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(throws: PrototypeError.self) { try store.readModel(model.id) }
    }

    @Test func phraseRidgeScoresTheMouthedPhraseHighest() throws {
        let labels = [UUID(), UUID(), UUID()]
        var shapes: [Shape] = []
        var trainingLabels: [UUID] = []
        for (channel, label) in labels.enumerated() {
            for take in 1...3 {
                shapes.append(try #require(Trace(motion(channel, duration: 1.5, warp: 1 + 0.08 * Double(take)))).shape)
                trainingLabels.append(label)
            }
        }
        let ridge = try #require(PhraseRidge(shapes: shapes, labels: trainingLabels))
        for (channel, label) in labels.enumerated() {
            let scores = ridge.scores(try #require(Trace(motion(channel, duration: 1.7, warp: 1.15))).shape)
            #expect(ridge.classes[scores.indices.max { scores[$0] < scores[$1] }!] == label)
        }
        #expect(PhraseRidge(shapes: Array(shapes.prefix(3)), labels: Array(trainingLabels.prefix(3))) == nil)
    }

    @Test func phraseRidgeWithOneTakePerPhraseUsesTheDefaultPenalty() throws {
        let labels = [UUID(), UUID(), UUID()]
        let shapes = try labels.indices.map { try #require(Trace(motion($0, duration: 1.5))).shape }
        let ridge = try #require(PhraseRidge(shapes: shapes, labels: labels))
        #expect(ridge.alpha == PhraseRidge.defaultAlpha)
        for (channel, label) in labels.enumerated() {
            let scores = ridge.scores(try #require(Trace(motion(channel, duration: 1.7, warp: 1.15))).shape)
            #expect(ridge.classes[scores.indices.max { scores[$0] < scores[$1] }!] == label)
        }
        let twoTakes = try labels.indices.flatMap { channel in
            try (1...2).map { take in try #require(Trace(motion(channel, duration: 1.5, warp: 1 + 0.1 * Double(take)))).shape }
        }
        #expect(PhraseRidge(shapes: twoTakes, labels: labels.flatMap { [$0, $0] })?.alpha != nil)
    }

    @Test func savedClassifierRebuildsTheSameMatches() throws {
        var examples: [Example] = []
        for (channel, label) in [UUID(), UUID()].enumerated() {
            for slot in 1...2 {
                examples.append(Example(label: label, slotIndex: slot,
                                        trace: try #require(Trace(motion(channel, duration: 1.5, warp: 1 + 0.1 * Double(slot))))))
            }
        }
        let classifier = MotionClassifier(examples)
        let restored = try JSONDecoder().decode(MotionClassifier.self, from: JSONEncoder().encode(classifier))
        let query = try #require(Trace(motion(1, duration: 1.6, warp: 1.2)))
        #expect(restored.match(query)?.ranked == classifier.match(query)?.ranked)
        #expect(restored.maxDistance == classifier.maxDistance)
    }

    @Test func benchmarkTrainsOnOneHalfOfTheRoundsAndTestsTheOther() throws {
        var examples: [Example] = []
        for (channel, label) in [UUID(), UUID()].enumerated() {
            for slot in 1...10 {
                examples.append(Example(label: label, slotIndex: slot,
                                        trace: try #require(Trace(motion(channel, duration: 1.5, warp: 1 + 0.03 * Double(slot))))))
            }
        }
        examples.append(Example(label: nil, slotIndex: nil, trace: try #require(Trace(motion(nil, duration: 1.5))), control: .idle))
        let result = Benchmark.run(training: examples, fresh: Array(examples.prefix(3)) + [examples.last!])
        #expect(result.forward.trials == 10 && result.backward.trials == 10)
        #expect(result.forward.top1 == 10 && result.backward.top1 == 10)
        #expect(result.a.trials == 3 && result.a.controls == 1 && result.a.rejected == 1)
    }

    @Test func phraseRevisionValidatesAndKeepsOnlyUnchangedPhrases() throws {
        let dataset = Dataset()
        #expect(dataset.phrases.count == 20)
        var drafts = dataset.phrases
        drafts.remove(at: 2)
        drafts[4].text = "改過的句子"
        drafts[5].text = "  \(drafts[5].text)  "
        drafts.append(Phrase(text: "新的句子"))
        let revised = try dataset.revisingPhrases(drafts).phrases

        #expect(revised.map(\.text).last == "新的句子")
        #expect(revised.count == 20)
        #expect(!revised.contains { $0.id == dataset.phrases[2].id })
        #expect(!dataset.phrases.contains { $0.id == revised[4].id })
        let kept = revised.indices.filter { $0 != 4 && $0 != revised.count - 1 }
        #expect(kept.allSatisfy { index in dataset.phrases.contains { $0.id == revised[index].id } })

        let fifty = (1...Dataset.phraseLimit).map { Phrase(text: "第\($0)句") }
        #expect(throws: Never.self) { try dataset.revisingPhrases(fifty) }
        for invalid in [
            fifty + [Phrase(text: "第五十一句")],
            [],
            [Phrase(text: "只有一句")],
            [Phrase(text: "謝謝"), Phrase(text: " 謝謝")],
            [Phrase(text: "好"), Phrase(text: "  ")],
            [Phrase(text: String(repeating: "字", count: Dataset.phraseLength + 1))]
        ] {
            #expect(throws: PrototypeError.self) { try dataset.revisingPhrases(invalid) }
        }
    }

    @Test func evaluationRepeatsShortListsAndAddsControls() throws {
        var dataset = Dataset()
        #expect(dataset.evaluationTrials().count == 20 + 4)
        dataset.phrases = Array(dataset.phrases.prefix(10))
        let trials = dataset.evaluationTrials()
        #expect(trials.count == 10 * 2 + 4)
        #expect(trials.filter { $0.control != nil }.count == 4)
    }

    @Test func collectionGoesRoundByRoundWithAnIdleControlAfterEachRound() throws {
        var dataset = Dataset()
        dataset.phrases = Array(dataset.phrases.prefix(3))
        let steps = recordAll(&dataset, from: 0)

        let idleIndexByRound = [0, 2, 4, 5, 6]
        #expect(Dataset.trainingControls.count == 7)
        var expected: [Dataset.Step] = []
        for round in 1...5 {
            expected += dataset.phrases.map { .slot(Slot(phraseID: $0.id, index: round)) }
            expected.append(.control(idleIndexByRound[round - 1]))
            if round == 1 { expected += [.control(1), .control(3)] }
        }
        #expect(steps == expected)
        #expect(idleIndexByRound.allSatisfy { Dataset.trainingControls[$0] == .idle })
        #expect([1, 3].allSatisfy { Dataset.trainingControls[$0] == .head })
    }

    @Test func redoingAnEarlierTakeKeepsTheCurrentRoundsIdleControlDue() throws {
        var dataset = Dataset()
        dataset.phrases = Array(dataset.phrases.prefix(2))
        var clock = 0.0
        for step in [Dataset.Step.slot(Slot(phraseID: dataset.phrases[0].id, index: 1)),
                     .slot(Slot(phraseID: dataset.phrases[1].id, index: 1)), .control(0), .control(1), .control(3),
                     .slot(Slot(phraseID: dataset.phrases[0].id, index: 2))] {
            clock += 1
            dataset.takes.append(record(step, in: dataset, at: clock))
        }
        clock += 1
        let redo = record(.slot(Slot(phraseID: dataset.phrases[1].id, index: 1)), in: dataset, at: clock)
        let original = try #require(dataset.takes.firstIndex { $0.phraseID == dataset.phrases[1].id && $0.slotIndex == 1 })
        dataset.takes[original].supersededBy = redo.id
        dataset.takes.append(redo)
        clock += 1
        dataset.takes.append(record(.slot(Slot(phraseID: dataset.phrases[1].id, index: 2)), in: dataset, at: clock))
        #expect(dataset.nextStep == .control(2))
    }

    @Test func backToBackDatasetOnlyNeedsItsRemainingIdleControls() throws {
        var dataset = Dataset()
        dataset.phrases = Array(dataset.phrases.prefix(3))
        var clock = 0.0
        for phrase in dataset.phrases {
            for slot in 1...5 {
                clock += 1
                dataset.takes.append(take(kind: .silent, phrase: phrase, slotIndex: slot, at: Date(timeIntervalSince1970: clock)))
            }
        }
        for index in 0..<4 {
            clock += 1
            dataset.takes.append(take(kind: .trainingControl, controlIndex: index, at: Date(timeIntervalSince1970: clock)))
        }
        #expect(recordAll(&dataset, from: clock) == (3...5).map { .control(Dataset.idleControl(round: $0)) })
        #expect(Dataset.trainingControls.indices.allSatisfy { dataset.trainingControl($0) != nil })
    }

    @Test func tenRoundDatasetIsCompleteAndTrainsOnEveryTake() throws {
        var dataset = Dataset()
        dataset.phrases = Array(dataset.phrases.prefix(3))
        var clock = 0.0
        for slot in 1...10 {
            for phrase in dataset.phrases {
                clock += 1
                dataset.takes.append(take(kind: .silent, phrase: phrase, slotIndex: slot, at: Date(timeIntervalSince1970: clock)))
            }
        }
        for (index, control) in ([.idle, .head, .idle, .head] + Array(repeating: Control.idle, count: 8)).enumerated() {
            clock += 1
            dataset.takes.append(take(kind: .trainingControl, control: control, controlIndex: index, at: Date(timeIntervalSince1970: clock)))
        }
        #expect(dataset.nextStep == nil)
        #expect(dataset.phrases.allSatisfy { dataset.takeCount(for: $0.id) == Dataset.rounds })
        #expect(dataset.trainingTakes.count == 3 * 10 + 12)
        #expect(Set(dataset.trainingTakes.map(\.id)) == Set(dataset.takes.map(\.id)))
    }

    @Test func trainUsesSilentTakesAndControlsOnly() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DatasetStore(folder: folder)
        var dataset = try store.load()
        let testPhrase = dataset.phrases[0]
        let outdated = take(kind: .silent, phrase: testPhrase, slotIndex: 1)
        let spoken = take(kind: .spoken, phrase: testPhrase, slotIndex: 1)
        dataset.takes += [outdated, spoken]
        for (channel, phrase) in dataset.phrases.prefix(2).enumerated() {
            let example = take(kind: .silent, phrase: phrase, slotIndex: 1)
            if channel == 0 { dataset.takes[0].supersededBy = example.id }
            try store.writeMotion(motion(channel, duration: 1.8), id: example.id)
            dataset.takes.append(example)
        }
        dataset.takes.append(take(kind: .evaluation, phrase: testPhrase))
        dataset.takes.append(take(kind: .practice))
        let control = take(kind: .trainingControl, controlIndex: 0)
        try store.writeMotion(motion(nil, duration: 1.5), id: control.id)
        dataset.takes.append(control)
        try store.save(dataset)

        let loaded = try store.load()
        #expect(loaded.nextStep == .slot(Slot(phraseID: loaded.phrases[2].id, index: 1)))
        let fitted = try ModelBundle.train(dataset: loaded, store: store)
        #expect(!fitted.trainingIDs.contains(outdated.id))
        #expect(!fitted.trainingIDs.contains(spoken.id))
        #expect(fitted.trainingIDs.count == 3)
        try store.writeModel(fitted)
        let restored = try store.readModel(fitted.id)
        #expect(restored.predict(Trace(motion(0, duration: 1.7, warp: 1.25))).phraseID == testPhrase.id)
    }

    @Test func confirmedPracticeTakeTrainsButStaysOutOfCrossValidation() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DatasetStore(folder: folder)
        var dataset = try store.load()
        dataset.phrases = Array(dataset.phrases.prefix(2))
        for (channel, phrase) in dataset.phrases.enumerated() {
            for slot in 1...2 {
                let example = take(kind: .silent, phrase: phrase, slotIndex: slot)
                try store.writeMotion(motion(channel, duration: 1.5, warp: 1 + 0.1 * Double(slot)), id: example.id)
                dataset.takes.append(example)
            }
        }
        var confirmed = take(kind: .practice)
        confirmed.confirmedPhraseID = dataset.phrases[1].id
        let unconfirmed = take(kind: .practice)
        for practice in [confirmed, unconfirmed] {
            try store.writeMotion(motion(1, duration: 1.7, warp: 1.2), id: practice.id)
            dataset.takes.append(practice)
        }
        try store.save(dataset)

        let loaded = try store.load()
        #expect(loaded.trainingTakes.contains { $0.id == confirmed.id })
        #expect(!loaded.trainingTakes.contains { $0.id == unconfirmed.id })
        let model = try ModelBundle.train(dataset: loaded, store: store)
        #expect(model.trainingIDs.count == 5)
        #expect(model.classifier.examples.filter { $0.label == dataset.phrases[1].id }.count == 3)

        let examples = try ModelBundle.loadExamples(loaded.trainingTakes, store: store)
        let practiceIndex = try #require(loaded.trainingTakes.firstIndex { $0.id == confirmed.id })
        #expect(CrossValidation.folds(examples).allSatisfy { !$0.train.contains(practiceIndex) && !$0.test.contains(practiceIndex) })
        #expect(CrossValidation.run(examples).overall.trials == 4)
    }

    @Test func legacyDatasetWithSpokenTakesAndTwoModelEvaluationsLoads() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let phrase = UUID()
        let spoken = UUID()
        let silent = UUID()
        let legacy = """
        {"modelID":"\(UUID())","phrases":[{"id":"\(phrase)","text":"Go ahead"}],
         "takes":[
          {"id":"\(spoken)","kind":"spoken","phraseID":"\(phrase)","label":"Go ahead","pairIndex":1,
           "recordedAt":"2026-11-01T08:00:00Z","startedAtUptime":10,"stoppedAtUptime":12,"audioStartedAtUptime":10.1,
           "sampleCount":100,"observedHz":50,"transcript":"go ahead"},
          {"id":"\(silent)","kind":"silent","phraseID":"\(phrase)","label":"Go ahead","pairIndex":1,
           "recordedAt":"2026-11-01T08:00:05Z","startedAtUptime":15,"stoppedAtUptime":17,"sampleCount":100,"observedHz":50}],
         "evaluations":[{"id":"\(UUID())","startedAt":"2026-11-01T09:00:00Z","modelID":"\(UUID())",
          "trials":[{"phrase":{"id":"\(phrase)","text":"Go ahead"}},{"control":"idle"}],
          "results":[
           {"takeID":"\(UUID())","spoken":{"text":"Unsure"},
            "combined":{"phraseID":"\(phrase)","text":"Go ahead","tentative":true,"alternative":"Stand by"}},
           {"takeID":"\(UUID())","spoken":{"phraseID":"\(phrase)","text":"Go ahead"},"combined":{"text":"Unsure"}}]}]}
        """
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(legacy.utf8).write(to: folder.appendingPathComponent("dataset.json"))
        let store = DatasetStore(folder: folder)

        for dataset in [try store.load(), try { try store.save(store.load()); return try store.load() }()] {
            #expect(dataset.trainingTakes.map(\.id) == [silent])
            #expect(dataset.nextStep == .control(Dataset.idleControl(round: 1)))
            #expect(dataset.takes.first { $0.id == spoken }?.transcript == "go ahead")
            let results = try #require(dataset.evaluations.first?.results)
            #expect(results[0].prediction.phraseID == phrase)
            #expect(results[0].prediction.tentative)
            #expect(results[1].prediction.candidates.isEmpty)
        }
    }

    @Test func crossValidationNeverTrainsOnHeldOutTake() throws {
        let labels = [UUID(), UUID(), UUID()]
        var examples: [Example] = []
        for (channel, label) in labels.enumerated() {
            for slot in 1...3 {
                let trace = try #require(Trace(motion(channel, duration: 1.5, warp: 1 + 0.1 * Double(slot))))
                examples.append(Example(label: label, slotIndex: slot, trace: trace))
            }
        }
        for control in [Control.idle, .head] {
            let trace = try #require(Trace(motion(control == .idle ? nil : 4, duration: 1.5, amplitude: 0.05)))
            examples.append(Example(label: nil, slotIndex: nil, trace: trace, control: control))
        }

        let folds = CrossValidation.folds(examples)
        #expect(folds.count == 3 + 2)
        #expect(folds.flatMap(\.test).sorted() == Array(examples.indices))
        for fold in folds {
            #expect(Set(fold.train).isDisjoint(with: fold.test))
            #expect(Set(fold.train).union(fold.test) == Set(examples.indices))
            let heldSlots = Set(fold.test.compactMap { examples[$0].label == nil ? nil : examples[$0].slotIndex })
            #expect(!fold.train.contains { examples[$0].label != nil && heldSlots.contains(examples[$0].slotIndex ?? 0) })
        }

        let report = CrossValidation.run(examples)
        #expect(report.overall.trials == 9)
        #expect(report.overall.top1 == 9)
        #expect(report.controlTrials == 2)
        #expect(report.roundGroups[1]?.trials == 9)
    }

    @Test func crossValidationSkipsTakesWithoutTrainingExamples() throws {
        let examples = try (0..<3).map { channel in
            Example(label: UUID(), slotIndex: 1, trace: try #require(Trace(motion(channel, duration: 1.5))))
        }
        let report = CrossValidation.run(examples)
        #expect(report.overall.trials == 0)
        #expect(report.skipped == 3)
    }

    private func recordAll(_ dataset: inout Dataset, from start: Double) -> [Dataset.Step] {
        var steps: [Dataset.Step] = []
        while let step = dataset.nextStep, steps.count < 1_000 {
            steps.append(step)
            dataset.takes.append(record(step, in: dataset, at: start + Double(steps.count)))
        }
        return steps
    }

    private func record(_ step: Dataset.Step, in dataset: Dataset, at seconds: Double) -> Take {
        let at = Date(timeIntervalSince1970: seconds)
        switch step {
        case let .slot(slot):
            let phrase = dataset.phrases.first { $0.id == slot.phraseID }
            return take(kind: .silent, phrase: phrase, slotIndex: slot.index, at: at)
        case let .control(index):
            return take(kind: .trainingControl, controlIndex: index, at: at)
        }
    }

    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private func motion(_ channel: Int?, duration: Double, warp: Double = 1, amplitude: Double = 0.07,
                        cycles: Double = 4) -> [MotionSample] {
        let steps = Int(duration * 50)
        return (0...steps).map { index in
            let progress = pow(Double(index) / Double(steps), warp)
            let value = amplitude * sin(progress * cycles * .pi) * sin(progress * .pi)
            let axis = (0..<6).map { $0 == channel ? value : 0 }
            return MotionSample(timestamp: 100 + Double(index) / 50,
                                rotationX: axis[0], rotationY: axis[1], rotationZ: axis[2],
                                accelerationX: axis[3], accelerationY: axis[4], accelerationZ: axis[5])
        }
    }

    private func take(kind: TakeKind, phrase: Phrase? = nil, slotIndex: Int? = nil, control: Control? = nil,
                      controlIndex: Int? = nil, at recordedAt: Date = Date()) -> Take {
        Take(id: UUID(), kind: kind, phraseID: phrase?.id, label: phrase?.text, slotIndex: slotIndex,
             control: control ?? controlIndex.map { Dataset.trainingControls[$0] }, controlIndex: controlIndex,
             evaluationID: nil, evaluationIndex: nil, recordedAt: recordedAt, startedAtUptime: 100,
             stoppedAtUptime: 102, sampleCount: 101, observedHz: 50)
    }
}
