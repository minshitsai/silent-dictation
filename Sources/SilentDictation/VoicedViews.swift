import AppKit
import SwiftUI

extension VoicedCollector {
    var enabledBinding: Binding<Bool> {
        Binding(get: { self.enabled }, set: { self.setEnabled($0) })
    }

    var totals: String { String(format: "%d 段 · %.1f 分鐘", segmentCount, seconds / 60) }

    func confirmDeleteAll() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "刪除全部出聲資料？"
        alert.informativeText = "會刪除 \(totals) 的文字與動作，無法復原。無聲錄製與模型不受影響。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "刪除").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { deleteAll() }
    }
}

/// The menu bar panel, available while the main window is closed.
struct VoicedMenu: View {
    @ObservedObject var collector: VoicedCollector
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("背景收集出聲資料", isOn: collector.enabledBinding)
                .toggleStyle(.switch)
                .font(.headline)
            Text(collector.status.text)
                .foregroundStyle(collector.status == .listening ? Color.primary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
            Text("已收集 \(collector.totals)")
            if !collector.recent.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("最近辨識").font(.headline)
                    ForEach(Array(collector.recent.enumerated()), id: \.offset) { _, text in
                        Text(text).lineLimit(2)
                    }
                }
            }
            HStack {
                Button("開啟主視窗") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "workspace")
                }
                Spacer()
                Button("刪除全部出聲資料…") { collector.confirmDeleteAll() }
                    .disabled(collector.segmentCount == 0)
            }
            Button("結束 Silent Dictation") { NSApp.terminate(nil) }
        }
        .padding(16)
        .frame(width: 320)
    }
}

/// A compact copy of the menu bar status for the main window footer.
struct VoicedStatusRow: View {
    @ObservedObject var collector: VoicedCollector

    var body: some View {
        HStack(spacing: 8) {
            Toggle("背景收集出聲資料", isOn: collector.enabledBinding)
                .toggleStyle(.switch)
                .controlSize(.small)
            Text(collector.enabled ? "\(collector.status.text) · \(collector.totals)" : collector.totals)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(collector.status.text)
        }
    }
}

/// The menu bar symbol, with a red dot while the microphone is open.
func voicedMenuIcon(collecting: Bool) -> NSImage {
    let symbol = NSImage(systemSymbolName: collecting ? "waveform.circle.fill" : "waveform.circle",
                         accessibilityDescription: "Silent Dictation")?
        .withSymbolConfiguration(.init(pointSize: 15, weight: .regular)) ?? NSImage()
    guard collecting else {
        symbol.isTemplate = true
        return symbol
    }
    let size = NSSize(width: symbol.size.width + 4, height: max(symbol.size.height, 16))
    // Drawn on demand so the symbol follows the menu bar's light or dark appearance.
    let image = NSImage(size: size, flipped: false) { rect in
        let origin = NSPoint(x: 0, y: (rect.height - symbol.size.height) / 2)
        let tinted = NSImage(size: symbol.size, flipped: false) { bounds in
            symbol.draw(in: bounds)
            NSColor.labelColor.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: NSRect(x: rect.width - 7, y: rect.height - 7, width: 7, height: 7)).fill()
        return true
    }
    image.accessibilityDescription = "Silent Dictation 收集中"
    return image
}
