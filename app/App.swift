import SwiftUI

@main
struct FileCleanerApp: App {
    private var roots: [String] {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--scan-root"), index + 1 < arguments.count {
            return [URL(fileURLWithPath: arguments[index + 1]).standardizedFileURL.path]
        }
        return [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path]
    }

    private let engine = EngineClient(historyDirectory: FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
    ).first?.appendingPathComponent("MacFileCleaner/Receipts", isDirectory: true))

    @StateObject private var updates = UpdateModel()

    var body: some Scene {
        Window("Obliterator", id: "cleaner") {
            ContentView(engine: engine, initialRoots: roots, updates: updates)
        }
        .defaultSize(width: 1160, height: 760)
        .windowResizability(.contentMinSize)
        Settings {
            SettingsView(updates: updates)
        }
    }
}
