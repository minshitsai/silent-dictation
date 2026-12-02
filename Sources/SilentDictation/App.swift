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
        } else if let index = arguments.firstIndex(of: "--benchmark") {
            let path = arguments.dropFirst(index + 1).first.flatMap { $0.hasPrefix("-") ? nil : $0 }
            exit(runBenchmark(folder: path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? DatasetStore.defaultFolder))
        } else {
            SilentDictationApp.main()
        }
    }
}

@MainActor
private struct SilentDictationApp: App {
    @StateObject private var session = Session()

    var body: some Scene {
        Window("Silent Dictation", id: "workspace") {
            WorkspaceView(session: session)
        }
        .defaultSize(width: 1060, height: 620)
    }
}
