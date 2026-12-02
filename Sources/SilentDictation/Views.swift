import AppKit
import SwiftUI

private let mint = Color(red: 0.45, green: 0.90, blue: 0.77)
private let panel = Color.white.opacity(0.055)
private let cardBorder = Color.white.opacity(0.10)

@MainActor
struct WorkspaceView: View {
    @ObservedObject var session: Session
    @AppStorage("showLiveMotionSidebar") private var showLiveMotionSidebar = true
    @State private var editing = false
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sidebar
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let error = session.loadingError {
                            Label(error, systemImage: "exclamationmark.triangle")
                        } else {
                            switch session.section {
                            case .collect: collection
                            case .practice: practice
                            case .evaluate: evaluation
                            }
                        }
                        if let message = session.message {
                            Text(message).font(.callout).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(27)
                }
                if showLiveMotionSidebar {
                    Divider()
                    LiveMotionSidebar(motion: session.motion) { session.displayMotion() }
                }
            }
            Divider()
            footer
        }
        .background(Color(red: 0.065, green: 0.085, blue: 0.10))
        .preferredColorScheme(.dark)
        .tint(mint)
        .frame(minWidth: showLiveMotionSidebar ? 935 : 790, minHeight: 575)
        .sheet(isPresented: $editing) {
            PhraseEditor(session: session, isPresented: $editing)
        }
        .onAppear {
            session.start()
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    handleKey(event)
                }
            }
        }
        .onDisappear {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard !editing, event.window == NSApp.mainWindow,
              !(event.window?.firstResponder is NSTextView),
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        else { return event }
        if event.keyCode == 49 {
            if !event.isARepeat && session.canRecord { session.toggleRecording() }
            return nil
        }
        if session.section == .practice, let candidates = session.practiceResult?.candidates,
           let rank = Int(event.charactersIgnoringModifiers ?? ""), candidates.indices.contains(rank - 1) {
            session.confirmPractice(candidates[rank - 1].id)
            return nil
        }
        // Esc is always consumed so AppKit never beeps.
        if event.keyCode == 53 {
            if session.recordingAt != nil { session.cancelRecording() }
            return nil
        }
        return event
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: "waveform")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(mint)
                .frame(width: 42, height: 42)
                .background(mint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Silent Dictation").font(.system(size: 20, weight: .semibold))
                Text("AirPods 動作實驗室").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Label(session.motion.title, systemImage: session.motion.rate == nil ? "circle" : "waveform.path")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(session.motion.rate == nil ? Color.orange : mint)
                    .monospacedDigit()
                Text(session.motion.detail)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button { session.retryMotion() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("重新連接 AirPods 動作")
            .accessibilityLabel("重新連接 AirPods 動作")
            .disabled(session.isBusy)
            Button {
                showLiveMotionSidebar.toggle()
            } label: {
                Image(systemName: "sidebar.right")
                    .foregroundStyle(showLiveMotionSidebar ? mint : Color.primary)
            }
            .help(showLiveMotionSidebar ? "隱藏即時動作" : "顯示即時動作")
            .accessibilityLabel(showLiveMotionSidebar ? "隱藏即時動作" : "顯示即時動作")
        }
        .padding(.horizontal, 22).padding(.vertical, 15)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Section.allCases) { section in
                Button {
                    session.section = section
                } label: {
                    Label(section.rawValue, systemImage: icon(section))
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .background(session.section == section ? mint.opacity(0.13) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(session.section == section ? mint : Color.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session.isBusy)
            }
            Divider().padding(.vertical, 9)
            HStack {
                Text("句子 \(session.dataset.phrases.count)").font(.subheadline.weight(.semibold))
                Spacer()
                Button("編輯") { editing = true }
                    .buttonStyle(.link)
                    .disabled(session.isBusy || session.loadingError != nil)
            }
            .padding(.horizontal, 9)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(session.dataset.phrases) { phrase in
                        Button {
                            session.section = .collect
                            session.selectPhrase(phrase.id)
                        } label: {
                            HStack {
                                Text(phrase.text).lineLimit(1)
                                Spacer(minLength: 5)
                                Text("\(session.dataset.takeCount(for: phrase.id))/\(Dataset.rounds)")
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            .padding(.horizontal, 9).padding(.vertical, 7)
                            .background(session.section == .collect && session.selectedSlot?.phraseID == phrase.id
                                        ? panel : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(session.isBusy || session.loadingError != nil)
                        .accessibilityLabel("\(phrase.text)，已錄 \(session.dataset.takeCount(for: phrase.id)) 次，共 \(Dataset.rounds) 次")
                    }
                }
            }
            Button {
                session.section = .collect
                session.selectControl(session.dataset.nextControl ?? 0)
            } label: {
                HStack {
                    Text("對照組")
                    Spacer()
                    Text("\(session.controlCount)/\(Dataset.trainingControls.count)")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.horizontal, 9).padding(.vertical, 7)
                .background(session.section == .collect && session.selectedControl != nil
                            ? panel : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.isBusy || session.loadingError != nil)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([session.store.folder])
            } label: {
                Label("本機錄製檔", systemImage: "folder")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
            }
            .buttonStyle(.plain)
        }
        .frame(width: 193)
        .padding(15)
    }

    private func icon(_ section: Section) -> String {
        switch section {
        case .collect: return "square.stack"
        case .practice: return "waveform"
        case .evaluate: return "chart.bar.xaxis"
        }
    }

    private var collection: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("收集無聲錄製").font(.title2.weight(.semibold))
                Text("已錄 \(session.takeCount) / \(session.dataset.phrases.count * Dataset.rounds) 次 · 對照組 \(session.controlCount) / \(Dataset.trainingControls.count)")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }

            if let prompt = session.prompt {
                VStack(alignment: .leading, spacing: 12) {
                    promptCard(prompt)
                    if let selectedSlot = session.selectedSlot {
                        slotPicker(selectedSlot)
                    } else if let selectedControl = session.selectedControl {
                        Picker("對照組", selection: Binding(get: { selectedControl }, set: { session.selectControl($0) })) {
                            ForEach(Dataset.trainingControls.indices, id: \.self) { index in
                                Text(controlName(index)).tag(index)
                            }
                        }
                        .disabled(session.isBusy)
                        .frame(maxWidth: 260)
                    }
                }
            } else {
                emptyCard("收集完成", "按「訓練」建立動作模型，或選一句檢視它的錄製。")
            }
        }
    }

    private func controlName(_ index: Int) -> String {
        let title = Dataset.trainingControls[index].title
        return Dataset.round(ofControl: index).map { "第 \($0) 輪 · \(title)" } ?? "\(title) \((Dataset.headControls.firstIndex(of: index) ?? 0) + 1)"
    }

    private func slotPicker(_ slot: Slot) -> some View {
        HStack(spacing: 9) {
            Picker("第幾輪", selection: Binding(get: { slot.index }, set: {
                session.selectSlot(Slot(phraseID: slot.phraseID, index: $0))
            })) {
                ForEach(1...Dataset.rounds, id: \.self) { index in
                    let recorded = session.dataset.take(in: Slot(phraseID: slot.phraseID, index: index)) != nil
                    Text(recorded ? "\(index) ✓" : "\(index)").tag(index)
                }
            }
            .frame(maxWidth: 150)
            if session.dataset.take(in: slot) != nil {
                Text("再錄一次會取代這一筆。").font(.callout).foregroundStyle(.secondary)
            }
        }
        .disabled(session.isBusy)
    }

    private func promptCard(_ prompt: Prompt) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(prompt.modeTitle, systemImage: "waveform.path")
                    .font(.caption.weight(.semibold))
                    .tracking(1.1)
                    .foregroundStyle(mint)
                Spacer()
                if session.recordingAt != nil {
                    Label("錄製中", systemImage: "record.circle")
                        .font(.caption.weight(.semibold)).foregroundStyle(.red)
                } else if session.section == .collect, let round = session.selectedSlot?.index
                            ?? session.selectedControl.flatMap(Dataset.round(ofControl:)) {
                    Text("第 \(round) 輪 / 共 \(Dataset.rounds) 輪")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Text(prompt.title)
                .font(.system(size: 40, weight: .semibold, design: .default))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(prompt.instruction).font(.callout).foregroundStyle(.secondary)
            if session.motion.rate == nil {
                Text("AirPods 動作開始串流後才能錄製。")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .card(padding: 20)
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("試試無聲默念").font(.title2.weight(.semibold))
            if let prompt = session.prompt {
                promptCard(prompt)
                if let result = session.practiceResult {
                    candidateBar(result)
                }
                if let model = session.currentModel {
                    Text("已訓練的句子 · " + model.phrases.map(\.text).joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else if session.isLoadingModel {
                emptyCard("載入模型中", "約需一秒，收集錄製可以繼續。")
            } else {
                emptyCard("請先訓練模型", "至少兩句各錄一次，再按「訓練」。")
            }
        }
    }

    private func candidateBar(_ result: Prediction) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(result.phraseID == nil ? "無法判斷" : result.tentative ? "最佳猜測" : "辨識結果")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if result.candidates.isEmpty {
                Text(result.text).font(.title.weight(.semibold)).foregroundStyle(Color.orange)
            }
            ForEach(Array(result.candidates.enumerated()), id: \.offset) { rank, phrase in
                Button { session.confirmPractice(phrase.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(rank + 1)").foregroundStyle(.secondary).monospacedDigit()
                        Text(phrase.text)
                            .foregroundStyle(rank > 0 ? Color.primary : result.tentative ? Color.orange : mint)
                    }
                    .font(rank == 0 ? .title.weight(.semibold) : .title3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("確認是「\(phrase.text)」（\(rank + 1)）")
            }
            HStack(spacing: 12) {
                Text(result.candidates.isEmpty ? "從清單選出你默念的句子，這筆就會加入訓練。"
                     : "按 1、2、3 或點選確認你默念的句子，這筆就會加入訓練。")
                    .font(.callout).foregroundStyle(.secondary)
                Menu("其他句子") {
                    ForEach(session.dataset.phrases) { phrase in
                        Button(phrase.text) { session.confirmPractice(phrase.id) }
                    }
                }
                .fixedSize()
            }
            .disabled(session.isBusy)
        }
        .card()
    }

    private var evaluation: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("用新的錄製評估").font(.title2.weight(.semibold))
            if let evaluation = session.activeEvaluation, let prompt = session.prompt {
                Text("第 \(evaluation.results.count + 1) / \(evaluation.trials.count) 題")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                ProgressView(value: Double(evaluation.results.count), total: Double(evaluation.trials.count))
                    .accessibilityLabel("評估進度")
                promptCard(prompt)
                Text("整輪結束後才會顯示結果。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                if session.isLoadingModel {
                    emptyCard("載入模型中", "約需一秒。")
                } else if session.activeEvaluation != nil {
                    emptyCard("無法開啟這一輪的模型", "這一輪的模型檔已無法開啟，可以開始新的一輪。")
                } else if let evaluation = session.latestEvaluation, evaluation.finished {
                    EvaluationReport(evaluation: evaluation)
                } else {
                    emptyCard("用新的錄製測準確度",
                              "每句無聲默念一次（\(Dataset.shortList) 句以內各兩次），再加 \(Dataset.evaluationControls.count) 個動作對照組，順序隨機。")
                }
                Button(session.latestEvaluation == nil ? "開始隨機評估" : "再評估一輪") {
                    session.beginEvaluation()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!session.canBeginEvaluation)
                if !session.canEvaluate {
                    Text("每句至少錄一次並完成訓練後，才能開始評估。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func emptyCard(_ title: String, _ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(message).font(.callout).foregroundStyle(.secondary)
        }
        .card()
    }

    private var footer: some View {
        HStack(spacing: 13) {
            Button {
                session.toggleRecording()
            } label: {
                HStack(spacing: 9) {
                    Text("空白鍵")
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
                    Text(session.recordingAt == nil ? "開始錄製" : "停止錄製")
                        .fontWeight(.semibold)
                }
                .padding(4)
            }
            .buttonStyle(.borderedProminent)
            .tint(session.recordingAt == nil ? mint : .red)
            .foregroundStyle(Color.black)
            .disabled(!session.canRecord)
            .accessibilityLabel(session.recordingAt == nil ? "開始錄製（空白鍵）" : "停止錄製（空白鍵）")

            if let started = session.recordingAt {
                TimelineView(.periodic(from: started, by: 0.1)) { tick in
                    Text(String(format: "%.1f 秒", max(0, tick.date.timeIntervalSince(started))))
                        .monospacedDigit().font(.callout).foregroundStyle(.red)
                }
                Text("Esc 取消").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("不開麥克風，只讀取 AirPods 動作").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                session.train()
            } label: {
                Label(session.isTraining ? "訓練中…" : "訓練", systemImage: "bolt")
                    .padding(4)
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!session.canTrain)
            .help("用已存的無聲錄製與對照組訓練動作模型")
        }
        .padding(.horizontal, 22).padding(.vertical, 12)
    }
}

@MainActor
private struct PhraseEditor: View {
    let session: Session
    @Binding var isPresented: Bool
    @State private var drafts: [Phrase] = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("編輯句子").font(.title2.weight(.semibold))
            Text("最多 \(Dataset.phraseLimit) 句，每句最多 \(Dataset.phraseLength) 個字。改過的句子會從第 1 次重新收集，舊錄製仍留在本機。")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 7) {
                    ForEach($drafts) { $draft in
                        HStack {
                            TextField("句子", text: $draft.text)
                            Button {
                                drafts.removeAll { $0.id == draft.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("刪除這一句")
                            .accessibilityLabel("刪除\(draft.text)")
                            .disabled(drafts.count <= Dataset.phraseMinimum)
                        }
                    }
                }
                .padding(.trailing, 4)
            }
            .frame(maxHeight: 360)
            Button {
                drafts.append(Phrase(text: ""))
            } label: {
                Label("新增句子", systemImage: "plus")
            }
            .disabled(drafts.count >= Dataset.phraseLimit)
            if let error { Text(error).font(.callout).foregroundStyle(.orange) }
            HStack {
                Text("\(drafts.count) / \(Dataset.phraseLimit) 句").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("取消") { isPresented = false }.keyboardShortcut(.cancelAction)
                Button("儲存") {
                    do {
                        try session.savePhrases(drafts)
                        isPresented = false
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear { drafts = session.dataset.phrases }
    }
}

private struct EvaluationReport: View {
    let evaluation: Evaluation

    private struct Score {
        var phraseTotal = 0
        var top1 = 0
        var top3 = 0
        var controlTotal = 0
        var controlRejected = 0
        var confusions: [String: Int] = [:]
    }

    private var score: Score {
        var tally = Score()
        for (trial, result) in zip(evaluation.trials, evaluation.results) {
            let guess = result.prediction
            if let phrase = trial.phrase {
                tally.phraseTotal += 1
                if guess.phraseID == phrase.id { tally.top1 += 1 }
                else { tally.confusions["\(phrase.text) → \(guess.text)", default: 0] += 1 }
                if guess.candidates.contains(where: { $0.id == phrase.id }) { tally.top3 += 1 }
            } else {
                tally.controlTotal += 1
                if guess.phraseID == nil { tally.controlRejected += 1 }
                else { tally.confusions["\(trial.title) → \(guess.text)", default: 0] += 1 }
            }
        }
        return tally
    }

    var body: some View {
        let score = score
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                metric("第一名正確", score.top1, score.phraseTotal)
                metric("前三名內", score.top3, score.phraseTotal)
                metric("對照組被拒絕", score.controlRejected, score.controlTotal)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("混淆").font(.subheadline.weight(.semibold))
                if score.confusions.isEmpty {
                    Text("沒有混淆").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(score.confusions.keys.sorted(), id: \.self) { confusion in
                    Text("\(confusion) · \(score.confusions[confusion, default: 0])").font(.caption)
                }
            }
            .card(padding: 13)
            DisclosureGroup("全部 \(evaluation.trials.count) 題結果") {
                ForEach(evaluation.trials.indices, id: \.self) { index in
                    let candidates = evaluation.results[index].prediction.candidates
                    VStack(alignment: .leading, spacing: 3) {
                        Text(evaluation.trials[index].title).fontWeight(.medium)
                        Text(candidates.isEmpty ? "不確定"
                             : candidates.enumerated().map { "\($0.offset + 1) \($0.element.text)" }.joined(separator: "   "))
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }
            }
            .font(.callout)
        }
    }

    private func metric(_ title: String, _ part: Int, _ whole: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(part)/\(whole)").font(.system(size: 33, weight: .semibold)).foregroundStyle(mint)
            Text(title).font(.callout).foregroundStyle(.secondary)
        }
        .card(padding: 13)
    }
}

private extension View {
    func card(padding: CGFloat = 15) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panel, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(cardBorder).allowsHitTesting(false))
    }
}
