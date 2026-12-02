import Foundation

/// The frozen recognizer benchmark, run on the app's own training and matching code.
/// A: train on all collection rounds and controls, test the evaluation takes.
/// B: train rounds 1-5 and test 6-10, then the reverse; controls always train.
enum Benchmark {
    struct Score {
        var trials = 0, top1 = 0, top3 = 0, controls = 0, rejected = 0

        mutating func add(_ label: UUID?, _ ranked: [UUID]) {
            guard let label else {
                controls += 1
                if ranked.isEmpty { rejected += 1 }
                return
            }
            trials += 1
            if ranked.first == label { top1 += 1 }
            if ranked.prefix(3).contains(label) { top3 += 1 }
        }

        static func + (a: Score, b: Score) -> Score {
            Score(trials: a.trials + b.trials, top1: a.top1 + b.top1, top3: a.top3 + b.top3,
                  controls: a.controls + b.controls, rejected: a.rejected + b.rejected)
        }
    }

    static func score(train: [Example], test: [Example]) -> Score {
        let classifier = MotionClassifier(train)
        return test.reduce(into: Score()) { $0.add($1.label, classifier.match($1.trace)?.ranked ?? []) }
    }

    /// `forward` trains on rounds 1-5 and tests 6-10; `backward` is the reverse.
    static func run(training: [Example], fresh: [Example]) -> (a: Score, forward: Score, backward: Score) {
        let controls = training.filter { $0.label == nil }
        let early = training.filter { $0.label != nil && ($0.slotIndex.map { $0 <= 5 } ?? false) }
        let late = training.filter { $0.label != nil && ($0.slotIndex.map { $0 > 5 } ?? false) }
        return (score(train: training, test: fresh),
                score(train: early + controls, test: late),
                score(train: late + controls, test: early))
    }
}

func runBenchmark(folder: URL) -> Int32 {
    let store = DatasetStore(folder: folder)
    guard store.exists else {
        fputs("找不到資料集：\(folder.appendingPathComponent("dataset.json").path)\n", stderr)
        return 1
    }
    do {
        let dataset = try store.load()
        let phraseIDs = Set(dataset.phrases.map(\.id))
        let freshTakes = dataset.takes.filter {
            $0.kind == .evaluation && $0.supersededBy == nil && ($0.control != nil || $0.phraseID.map(phraseIDs.contains) == true)
        }
        let training = try ModelBundle.loadExamples(dataset.trainingTakes, store: store)
        let fresh = try ModelBundle.loadExamples(freshTakes, store: store)
        let started = Date()
        let classifier = MotionClassifier(training)
        let trainingSeconds = Date().timeIntervalSince(started)
        let scratch = DatasetStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        _ = try scratch.load()
        let saved = ModelBundle(phrases: dataset.phrases, trainingIDs: [], classifier: classifier)
        try scratch.writeModel(saved)
        let opening = Date()
        _ = try scratch.readModel(saved.id)
        let openingSeconds = Date().timeIntervalSince(opening)
        let (a, forward, backward) = Benchmark.run(training: training, fresh: fresh)
        let b = forward + backward
        let phraseTakes = training.filter { $0.label != nil }.count
        print("takes: train \(phraseTakes) phrase + \(training.count - phraseTakes) controls, fresh \(a.trials) phrase + \(a.controls) controls")
        print("A  top1 \(a.top1)/\(a.trials)  top3 \(a.top3)/\(a.trials)  controls rejected \(a.rejected)/\(a.controls)")
        print(String(format: "training on all takes: %.2f s; opening the saved model: %.2f s", trainingSeconds, openingSeconds))
        // B needs takes from both rounds 1-5 and 6-10.
        guard forward.trials > 0, backward.trials > 0 else {
            print("B  無資料（需要第 1 到 5 輪與第 6 到 10 輪的錄製）")
            print("A+B top1 \(a.top1)/\(a.trials)  top3 \(a.top3)/\(a.trials)  (A only)")
            return 0
        }
        print("B  top1 \(b.top1)/\(b.trials)  top3 \(b.top3)/\(b.trials)  (1-5->6-10 top1 \(forward.top1) top3 \(forward.top3) of \(forward.trials); 6-10->1-5 top1 \(backward.top1) top3 \(backward.top3) of \(backward.trials))")
        print("A+B top1 \(a.top1 + b.top1)/\(a.trials + b.trials)  top3 \(a.top3 + b.top3)/\(a.trials + b.trials)")
        return 0
    } catch {
        fputs("基準測試失敗：\(error.localizedDescription)\n", stderr)
        return 1
    }
}
