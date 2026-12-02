import Foundation

/// Compares spoken and silent takes of the same phrases with the classifier's own trace distance.
enum VoicedComparison {
    struct Item {
        let spoken: Bool
        let phraseID: UUID
        let slotIndex: Int?
        let trace: Trace
    }

    enum Pair: String, CaseIterable {
        case silentSameSilent = "無聲對無聲 · 同句不同輪"
        case spokenSameSilent = "出聲對無聲 · 同句"
        case spokenSameSpoken = "出聲對出聲 · 同句不同輪"
        case silentOtherSilent = "無聲對無聲 · 不同句"
        case spokenOtherSilent = "出聲對無聲 · 不同句"
    }

    struct Report {
        var spokenCount = 0
        var silentCount = 0
        var distances: [Pair: [Double]] = [:]
        var magnitudeRatio: Double?
        /// Silent takes ranked against spoken templates only.
        var crossModal = CrossValidation.Tally()
        var crossModalPhrases = 0
        /// Silent takes ranked against silent takes of the other slots, without the classifier's gates.
        var baseline = CrossValidation.Tally()
        var baselinePhrases = 0
    }

    static func items(_ dataset: Dataset, store: DatasetStore) -> (items: [Item], missing: Int) {
        var missing = 0
        let items = dataset.takes.compactMap { take -> Item? in
            guard take.supersededBy == nil, take.kind == .spoken || take.kind == .silent,
                  let phraseID = take.phraseID else { return nil }
            guard let trace = (try? store.readMotion(take.id)).flatMap(Trace.init) else {
                missing += 1
                return nil
            }
            return Item(spoken: take.kind == .spoken, phraseID: phraseID, slotIndex: take.slotIndex, trace: trace)
        }
        return (items, missing)
    }

    /// Text compared without punctuation, symbols, whitespace, or full-width forms.
    static func phraseKey(_ text: String) -> String {
        let ignored = CharacterSet.punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines)
        let kept = text.unicodeScalars.filter { !ignored.contains($0) }
        return String(String.UnicodeScalarView(kept)).folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
    }

    /// The phrase a voiced transcript says, if it says exactly one of them.
    static func phrase(for transcript: String, in phrases: [Phrase]) -> Phrase? {
        let key = phraseKey(transcript)
        return phrases.first { phraseKey($0.text) == key }
    }

    /// Voiced segments whose transcript is a dataset phrase, as spoken items trimmed to the utterance.
    static func voicedItems(_ phrases: [Phrase], store: VoicedStore) -> [Item] {
        store.segments().compactMap { segment in
            guard let phrase = phrase(for: segment.text, in: phrases),
                  let motion = try? store.readMotion(segment.id),
                  let trace = Trace(VoicedStore.slice(motion, from: segment.startedAtUptime, to: segment.endedAtUptime))
            else { return nil }
            return Item(spoken: true, phraseID: phrase.id, slotIndex: nil, trace: trace)
        }
    }

    static func run(_ items: [Item]) -> Report {
        var report = Report()
        report.spokenCount = items.filter(\.spoken).count
        report.silentCount = items.count - report.spokenCount
        let shapes = items.map(\.trace.relativeMotion)
        var distance = [[Double]](repeating: [], count: items.count)
        for i in items.indices {
            distance[i] = items.indices.map { j in j < i ? distance[j][i] : (j == i ? 0 : shapes[i].distance(to: shapes[j])) }
        }

        for i in items.indices {
            for j in items.indices where j > i {
                guard let pair = pair(items[i], items[j]) else { continue }
                report.distances[pair, default: []].append(distance[i][j])
            }
        }

        let mean = { (values: [Double]) in values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        if let spoken = mean(items.filter(\.spoken).map(\.trace.magnitude)),
           let silent = mean(items.filter { !$0.spoken }.map(\.trace.magnitude)) {
            report.magnitudeRatio = spoken / silent
        }

        let silent = items.indices.filter { !items[$0].spoken }
        let spoken = items.indices.filter { items[$0].spoken }
        report.crossModalPhrases = Set(spoken.map { items[$0].phraseID }).count
        report.baselinePhrases = Set(silent.map { items[$0].phraseID }).count
        for query in silent {
            let label = items[query].phraseID
            // Only phrases that have a template can be scored.
            if spoken.contains(where: { items[$0].phraseID == label }) {
                let crossModal = ranked(query, templates: spoken, items: items, distance: distance)
                report.crossModal.add(label, Array(crossModal.prefix(MotionClassifier.candidateLimit)))
            }
            let others = silent.filter { $0 != query && items[$0].slotIndex != items[query].slotIndex }
            let baseline = ranked(query, templates: others, items: items, distance: distance)
            if others.contains(where: { items[$0].phraseID == label }) {
                report.baseline.add(label, Array(baseline.prefix(MotionClassifier.candidateLimit)))
            }
        }
        return report
    }

    private static func pair(_ a: Item, _ b: Item) -> Pair? {
        let same = a.phraseID == b.phraseID
        let sameSlot = a.slotIndex != nil && a.slotIndex == b.slotIndex
        switch (a.spoken, b.spoken) {
        case (false, false): return same ? (sameSlot ? nil : .silentSameSilent) : .silentOtherSilent
        case (true, true): return same && !sameSlot ? .spokenSameSpoken : nil
        default: return same ? .spokenSameSilent : .spokenOtherSilent
        }
    }

    /// Phrases ordered by their nearest template.
    private static func ranked(_ query: Int, templates: [Int], items: [Item], distance: [[Double]]) -> [UUID] {
        var nearest: [UUID: Double] = [:]
        for template in templates {
            let label = items[template].phraseID
            nearest[label] = min(nearest[label] ?? .infinity, distance[query][template])
        }
        return nearest.sorted { $0.value == $1.value ? $0.key.uuidString < $1.key.uuidString : $0.value < $1.value }.map(\.key)
    }
}

func runVoicedComparison(folder: URL) -> Int32 {
    let store = DatasetStore(folder: folder)
    guard store.exists else {
        fputs("找不到資料集：\(folder.appendingPathComponent("dataset.json").path)\n", stderr)
        return 1
    }
    do {
        let dataset = try store.load()
        let (stored, missing) = VoicedComparison.items(dataset, store: store)
        let voicedStore = VoicedStore(folder: folder.appendingPathComponent("voiced", isDirectory: true))
        let voiced = VoicedComparison.voicedItems(dataset.phrases, store: voicedStore)
        let report = VoicedComparison.run(stored + voiced)
        let number = { (value: Double?) in value.map { String(format: "%.3f", $0) } ?? "無資料" }
        let percent = { (part: Int, whole: Int) in
            whole == 0 ? "無資料" : String(format: "%.1f%% (%d/%d)", Double(part) * 100 / Double(whole), part, whole)
        }
        let chance = { (phrases: Int, top: Int) in
            phrases == 0 ? "無資料" : String(format: "%.1f%%", Double(min(top, phrases)) * 100 / Double(phrases))
        }
        print("出聲與無聲比較 · 出聲 \(report.spokenCount) 筆 · 無聲 \(report.silentCount) 筆 · 動作檔缺漏或過短 \(missing) 筆")
        print("背景出聲段落 \(voicedStore.segments().count) 段 · 符合句子 \(voiced.count) 段")
        for phrase in dataset.phrases {
            let count = voiced.filter { $0.phraseID == phrase.id }.count
            if count > 0 { print("\(phrase.text)\t\(count)") }
        }
        if report.spokenCount == 0 { print("沒有出聲錄製，出聲相關欄位為無資料。") }
        print("配對\t組數\t平均距離\t中位數距離")
        for pair in VoicedComparison.Pair.allCases {
            let values = report.distances[pair] ?? []
            let sorted = values.sorted()
            let median = sorted.isEmpty ? nil : sorted.count % 2 == 1 ? sorted[sorted.count / 2]
                : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
            let mean = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
            print("\(pair.rawValue)\t\(values.count)\t\(number(mean))\t\(number(median))")
        }
        print("動作幅度比（出聲 / 無聲）\t\(number(report.magnitudeRatio))")
        print("以出聲為範本辨識無聲 · 第一名\t\(percent(report.crossModal.top1, report.crossModal.trials))\t隨機 \(chance(report.crossModalPhrases, 1))")
        print("以出聲為範本辨識無聲 · 前三名\t\(percent(report.crossModal.top3, report.crossModal.trials))\t隨機 \(chance(report.crossModalPhrases, 3))")
        print("無聲保留一輪最近句 · 第一名\t\(percent(report.baseline.top1, report.baseline.trials))\t隨機 \(chance(report.baselinePhrases, 1))")
        print("無聲保留一輪最近句 · 前三名\t\(percent(report.baseline.top3, report.baseline.trials))\t隨機 \(chance(report.baselinePhrases, 3))")
        print("最近句不套用分類器的動作門檻與對照組拒絕，數字不能直接和 --cross-validate 比較。")
        return 0
    } catch {
        fputs("比較失敗：\(error.localizedDescription)\n", stderr)
        return 1
    }
}
