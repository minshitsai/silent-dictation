import Foundation

/// Leave-one-slot-out cross-validation over the stored silent takes and motion controls.
enum CrossValidation {
    /// Results are also grouped by rounds 1-5 and 6-10: the first five rounds of early datasets were recorded back to back.
    static let roundGroup = 5

    static func roundGroupStart(_ slot: Int) -> Int { (slot - 1) / roundGroup * roundGroup + 1 }

    struct Fold {
        let train: [Int]
        let test: [Int]
    }

    struct Tally {
        var trials = 0
        var top1 = 0
        var top3 = 0

        mutating func add(_ label: UUID, _ ranked: [UUID]) {
            trials += 1
            if ranked.first == label { top1 += 1 }
            if ranked.contains(label) { top3 += 1 }
        }
    }

    struct Report {
        var phrases: [UUID: Tally] = [:]
        /// Keyed by the first round of each group of `roundGroup` rounds.
        var roundGroups: [Int: Tally] = [:]
        var controlTrials = 0
        var controlsRejected = 0
        /// Phrase takes whose phrase had no training example in their fold.
        var skipped = 0

        var overall: Tally {
            phrases.values.reduce(into: Tally()) {
                $0.trials += $1.trials
                $0.top1 += $1.top1
                $0.top3 += $1.top3
            }
        }
    }

    /// Values are example indices. Phrase takes without a slot (confirmed practice takes) are left out so results stay comparable.
    static func folds(_ examples: [Example]) -> [Fold] {
        let all = examples.indices.filter { examples[$0].label == nil || examples[$0].slotIndex != nil }
        let slots = Set(examples.compactMap { $0.label == nil ? nil : $0.slotIndex }).sorted()
        let slotFolds = slots.map { slot in
            Fold(train: all.filter { examples[$0].label == nil || examples[$0].slotIndex != slot },
                 test: all.filter { examples[$0].label != nil && examples[$0].slotIndex == slot })
        }
        let controlFolds = all.filter { examples[$0].label == nil }.map { held in
            Fold(train: all.filter { $0 != held }, test: [held])
        }
        return slotFolds + controlFolds
    }

    static func run(_ examples: [Example]) -> Report {
        var report = Report()
        for fold in folds(examples) {
            let training = fold.train.map { examples[$0] }
            let trainedLabels = Set(training.compactMap(\.label))
            let classifier = MotionClassifier(training)
            for index in fold.test {
                let example = examples[index]
                if let label = example.label, !trainedLabels.contains(label) {
                    report.skipped += 1
                    continue
                }
                let ranked = classifier.match(example.trace)?.ranked ?? []
                if let label = example.label {
                    report.phrases[label, default: Tally()].add(label, ranked)
                    if let slot = example.slotIndex {
                        report.roundGroups[roundGroupStart(slot), default: Tally()].add(label, ranked)
                    }
                } else {
                    report.controlTrials += 1
                    if ranked.isEmpty { report.controlsRejected += 1 }
                }
            }
        }
        return report
    }
}

func runCrossValidation(folder: URL) -> Int32 {
    let store = DatasetStore(folder: folder)
    guard store.exists else {
        fputs("找不到資料集：\(folder.appendingPathComponent("dataset.json").path)\n", stderr)
        return 1
    }
    do {
        let dataset = try store.load()
        let examples = try ModelBundle.loadExamples(dataset.trainingTakes, store: store)
        let report = CrossValidation.run(examples)
        let percent = { (part: Int, whole: Int) in
            whole == 0 ? "無資料" : String(format: "%.1f%% (%d/%d)", Double(part) * 100 / Double(whole), part, whole)
        }
        print("交叉驗證（每次保留一輪錄製）· \(report.phrases.count) 句 · \(report.overall.trials) 筆無聲錄製 · \(report.controlTrials) 筆對照")
        print("句子\t次數\t第一名\t前三名")
        for phrase in dataset.phrases {
            guard let tally = report.phrases[phrase.id] else { continue }
            print("\(phrase.text)\t\(tally.trials)\t\(tally.top1)\t\(tally.top3)")
        }
        let overall = report.overall
        print("整體第一名\t\(percent(overall.top1, overall.trials))")
        print("整體前三名\t\(percent(overall.top3, overall.trials))")
        for (first, tally) in report.roundGroups.sorted(by: { $0.key < $1.key }) {
            let rounds = "第 \(first) 到 \(first + CrossValidation.roundGroup - 1) 輪"
            print("\(rounds) 第一名\t\(percent(tally.top1, tally.trials))")
            print("\(rounds) 前三名\t\(percent(tally.top3, tally.trials))")
        }
        print("對照組拒絕\t\(percent(report.controlsRejected, report.controlTrials))")
        print("略過（該輪沒有同句的訓練錄製）\t\(report.skipped)")
        return 0
    } catch {
        fputs("交叉驗證失敗：\(error.localizedDescription)\n", stderr)
        return 1
    }
}
