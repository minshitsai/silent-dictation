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
            let path = arguments.dropFirst(index + 1).first.flatMap { $0.hasPrefix("-") ? nil : $0 }
            let folder = path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? DatasetStore.defaultFolder
            exit(runCrossValidation(folder: folder))
        } else {
            SilentDictationApp.main()
        }
    }
}

@MainActor
private struct SilentDictationApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var session = Session()

    var body: some Scene {
        Window("Silent Dictation", id: "workspace") {
            WorkspaceView(session: session)
        }
        .defaultSize(width: 1060, height: 620)
    }
}

// Keeps the app and its dictation hotkey alive after the window closes.
private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
