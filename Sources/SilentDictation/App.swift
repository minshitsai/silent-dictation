import AppKit
import SwiftUI

@main
enum Entry {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--probe-motion") {
            runMotionProbe()
        } else if let index = arguments.firstIndex(of: "--cross-validate") {
            exit(runCrossValidation(folder: folderArgument(arguments, after: index)))
        } else if let index = arguments.firstIndex(of: "--compare-voiced") {
            exit(runVoicedComparison(folder: folderArgument(arguments, after: index)))
        } else if let index = arguments.firstIndex(of: "--voiced-selftest"), let path = arguments.dropFirst(index + 1).first {
            exit(runVoicedSelfTest(path: path))
        } else {
            SilentDictationApp.main()
        }
    }
}

private func folderArgument(_ arguments: [String], after index: Int) -> URL {
    let path = arguments.dropFirst(index + 1).first.flatMap { $0.hasPrefix("-") ? nil : $0 }
    return path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? DatasetStore.defaultFolder
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    // The menu bar item keeps background collection running after the window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@MainActor
private struct SilentDictationApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var session: Session
    @StateObject private var collector: VoicedCollector

    init() {
        let feed = MotionFeed()
        _session = StateObject(wrappedValue: Session(feed: feed))
        _collector = StateObject(wrappedValue: VoicedCollector(feed: feed))
    }

    var body: some Scene {
        Window("Silent Dictation", id: "workspace") {
            WorkspaceView(session: session, collector: collector)
        }
        .defaultSize(width: 1060, height: 620)
        MenuBarExtra {
            VoicedMenu(collector: collector)
        } label: {
            Image(nsImage: voicedMenuIcon(collecting: collector.isCollecting))
        }
        .menuBarExtraStyle(.window)
    }
}
