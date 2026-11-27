import Foundation

private struct SmokeError: Error {
    let detail: String
}

private func require(_ assertion: @autoclosure () -> Bool, _ detail: String) throws {
    guard assertion() else { throw SmokeError(detail: detail) }
}

@main
struct EngineSmoke {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else {
            throw SmokeError(detail: "Supply Python and the app engine script")
        }
        let engine = EngineClient(
            python: URL(fileURLWithPath: arguments[1]),
            script: URL(fileURLWithPath: arguments[2])
        )
        let files = FileManager.default
        let root = files.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("cleaner-app-smoke-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }

        let first = root.appendingPathComponent("副本 1.zip")
        let second = root.appendingPathComponent("副本 2.zip")
        let ordinary = root.appendingPathComponent("project/test-results", isDirectory: true)
        let protected = root.appendingPathComponent("project/.playwright-mcp", isDirectory: true)
        try files.createDirectory(at: ordinary, withIntermediateDirectories: true)
        try files.createDirectory(at: protected, withIntermediateDirectories: true)
        let ordinaryLog = ordinary.appendingPathComponent("run.log")
        let protectedLog = protected.appendingPathComponent("capture-001.log")
        try Data("unique matched fixture".utf8).write(to: first)
        try Data("unique matched fixture".utf8).write(to: second)
        try Data("cleanable".utf8).write(to: ordinaryLog)
        try Data("protected".utf8).write(to: protectedLog)

        let outcome = try await engine.scan([root.path])
        let pairs = outcome.rows.filter { $0.group != nil }
        try require(pairs.count == 2 && pairs.allSatisfy(\.selectable), "Expected two selectable duplicate rows")
        try require(outcome.rows.contains { $0.path.hasSuffix("/project/test-results/run.log") && $0.selectable },
                    "Ordinary test output should be selectable")
        try require(outcome.rows.contains { $0.path.hasSuffix("/project/.playwright-mcp/capture-001.log") && !$0.selectable },
                    "Protected output should be visible but disabled")

        let oversubscribed = try await engine.move(pairs.map(\.path), snapshot: outcome.snapshot)
        try require(oversubscribed.count == 2 && oversubscribed.allSatisfy { $0.status != "moved" },
                    "The complete duplicate group must be refused")
        try require(files.fileExists(atPath: first.path) && files.fileExists(atPath: second.path),
                    "The rejected batch must keep both paths")

        try Data("changed after scanning".utf8).write(to: first)
        guard let earlierPath = pairs.first(where: { $0.path.hasSuffix("/" + first.lastPathComponent) })?.path else {
            throw SmokeError(detail: "Missing first fixture in the scan")
        }
        let changed = try await engine.move([earlierPath], snapshot: outcome.snapshot)
        try require(changed.count == 1 && changed[0].status != "moved", "A changed file must be refused")
        let after = try Data(contentsOf: first)
        try require(after == Data("changed after scanning".utf8), "A changed file must remain intact")
        print("Swift transport, AI protection, duplicate and stale-file guards passed")
    }
}
