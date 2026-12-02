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
        } else {
            SilentDictationApp.main()
        }
    }
}

private func folderArgument(_ arguments: [String], after index: Int) -> URL {
    let path = arguments.dropFirst(index + 1).first.flatMap { $0.hasPrefix("-") ? nil : $0 }
    return path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? DatasetStore.defaultFolder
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
