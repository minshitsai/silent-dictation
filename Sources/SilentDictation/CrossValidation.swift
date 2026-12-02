import Foundation

/// Leave-one-slot-out cross-validation over the stored silent takes and motion controls.
enum CrossValidation {
    struct Fold {
        let train: [Int]
        let test: [Int]
    }

    struct Tally {
        var trials = 0
        var top1 = 0
        var top3 = 0
    }

    struct Report {
        var phrases: [UUID: Tally] = [:]
        var controlTrials = 0
        var controlsRejected = 0

        var overall: Tally {
            phrases.values.reduce(into: Tally()) {
                $0.trials += $1.trials
                $0.top1 += $1.top1
                $0.top3 += $1.top3
            }
        }
    }

    /// Holds out every phrase take of one slot index at a time, then each control once. Values are example indices.
    static func folds(_ examples: [Example]) -> [Fold] {
        let all = Array(examples.indices)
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
            let classifier = MotionClassifier(fold.train.map { examples[$0] })
            for index in fold.test {
                let example = examples[index]
                let ranked = classifier.match(example.trace)?.ranked ?? []
                if let label = example.label {
                    var tally = report.phrases[label, default: Tally()]
                    tally.trials += 1
                    if ranked.first == label { tally.top1 += 1 }
                    if ranked.contains(label) { tally.top3 += 1 }
                    report.phrases[label] = tally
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
        print("留一槽交叉驗證 · \(report.phrases.count) 句 · \(report.overall.trials) 筆靜音錄製 · \(report.controlTrials) 筆對照")
        print("句子\t次數\ttop-1\ttop-3")
        for phrase in dataset.phrases {
            guard let tally = report.phrases[phrase.id] else { continue }
            print("\(phrase.text)\t\(tally.trials)\t\(tally.top1)\t\(tally.top3)")
        }
        let overall = report.overall
        print("整體 top-1\t\(percent(overall.top1, overall.trials))")
        print("整體 top-3\t\(percent(overall.top3, overall.trials))")
        print("對照組拒絕\t\(percent(report.controlsRejected, report.controlTrials))")
        return 0
    } catch {
        fputs("交叉驗證失敗：\(error.localizedDescription)\n", stderr)
        return 1
    }
}
