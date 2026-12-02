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
            let folder = arguments.indices.contains(index + 1)
                ? URL(fileURLWithPath: arguments[index + 1], isDirectory: true) : DatasetStore.defaultFolder
            exit(runCrossValidation(folder: folder))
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
