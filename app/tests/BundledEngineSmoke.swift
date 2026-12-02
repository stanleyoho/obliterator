import Foundation

private struct SmokeError: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
}

@main
struct BundledEngineSmoke {
    static func main() async {
        do {
            try await scanFixture()
            print("Bundled engine scan passed")
        } catch {
            FileHandle.standardError.write(Data("Bundled engine scan failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func scanFixture() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 2,
              let bundle = Bundle(url: URL(fileURLWithPath: arguments[1], isDirectory: true)) else {
            throw SmokeError(detail: "Supply the path to Obliterator.app")
        }
        let engine = EngineClient(bundle: bundle)
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("obliterator-smoke-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }

        let first = root.appendingPathComponent("原始 副本.zip")
        let second = root.appendingPathComponent("另一 副本.zip")
        let distinct = root.appendingPathComponent("不同 內容.zip")
        let duplicateData = Data("matching fixture content".utf8)
        try duplicateData.write(to: first)
        try duplicateData.write(to: second)
        try Data("distinct fixture content".utf8).write(to: distinct)

        let outcome = try await engine.scan([root.path])
        guard outcome.warnings.isEmpty else {
            throw SmokeError(detail: "Unexpected scan warnings: \(outcome.warnings)")
        }
        let duplicates = outcome.rows.filter { $0.group != nil }
        let duplicatePaths = duplicates.map {
            URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path
        }
        guard duplicates.count == 2,
              Set(duplicates.compactMap(\.group)).count == 1,
              Set(duplicatePaths) == Set([first.path, second.path]) else {
            throw SmokeError(detail: "Expected one group with both matched fixtures, found: \(duplicatePaths)")
        }
    }
}
