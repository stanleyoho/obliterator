import Foundation

struct AuditRow: Codable, Identifiable, Hashable, Sendable {
    let path: String
    let bytes: Int64
    let modified: Double
    let categories: [String]
    let reason: String
    let selectable: Bool
    let group: String?

    var id: String { path }
}

struct AuditOutcome: Sendable {
    let rows: [AuditRow]
    let warnings: [String]
    let snapshot: Data
}

struct Receipt: Codable, Hashable, Sendable {
    let original: String
    let trash: String
    let identity: [Int64]
}

struct ActionResult: Codable, Hashable, Sendable {
    let path: String
    let status: String
    let message: String
    let receipt: Receipt?
}

private struct ScanResponse: Decodable {
    let rows: [AuditRow]
    let warnings: [String]
}

private struct ActionResponse: Decodable {
    let results: [ActionResult]
}

private struct ProtocolError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct EngineClient: Sendable {
    private let python: URL?
    private let script: URL
    private let historyDirectory: URL?

    init(bundle: Bundle = .main, historyDirectory: URL? = nil) {
        self.python = Self.bundledPython(in: bundle)
        self.script = bundle.bundleURL.appendingPathComponent("Contents/Resources/app_engine.py")
        self.historyDirectory = historyDirectory
    }

    init(python: URL?, script: URL? = nil, historyDirectory: URL? = nil) {
        self.python = python ?? Self.bundledPython(in: .main)
        self.script = script ?? Bundle.main.url(forResource: "app_engine", withExtension: "py")
            ?? URL(fileURLWithPath: "app_engine.py")
        self.historyDirectory = historyDirectory
    }

    private static func bundledPython(in bundle: Bundle) -> URL? {
        guard let path = bundle.object(forInfoDictionaryKey: "ObliteratorPythonPath") as? String,
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".."
              }) else { return nil }
        return bundle.bundleURL.appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent(path, isDirectory: false)
    }

    func backupReceipts() -> [Receipt] {
        guard let historyDirectory,
              let urls = try? FileManager.default.contentsOfDirectory(
                at: historyDirectory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
              ) else { return [] }
        let decoder = JSONDecoder()
        return urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard url.pathExtension == "json", url.deletingPathExtension().lastPathComponent.count == 64,
                  values?.isRegularFile == true, values?.isSymbolicLink != true,
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(Receipt.self, from: data)
        }
    }

    func scan(_ roots: [String]) async throws -> AuditOutcome {
        let request = try JSONSerialization.data(withJSONObject: ["roots": roots])
        let data = try await run("scan", request)
        let response = try JSONDecoder().decode(ScanResponse.self, from: data)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let snapshot = object?["snapshot"], JSONSerialization.isValidJSONObject(snapshot) else {
            throw ProtocolError(message: "掃描結果缺少檔案核對資料。請重新掃描。")
        }
        return AuditOutcome(
            rows: response.rows,
            warnings: response.warnings,
            snapshot: try JSONSerialization.data(withJSONObject: snapshot)
        )
    }

    func move(_ paths: [String], snapshot: Data) async throws -> [ActionResult] {
        let object = try JSONSerialization.jsonObject(with: snapshot)
        let request = try JSONSerialization.data(withJSONObject: ["paths": paths, "snapshot": object])
        return try await action("move", request)
    }

    func restore(_ receipt: Receipt) async throws -> [ActionResult] {
        struct Request: Encodable { let receipt: Receipt }
        let request = try JSONEncoder().encode(Request(receipt: receipt))
        return try await action("restore", request)
    }

    private func action(_ command: String, _ request: Data) async throws -> [ActionResult] {
        let output = try await run(command, request)
        return try JSONDecoder().decode(ActionResponse.self, from: output).results
    }

    private func run(_ command: String, _ request: Data) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let files = FileManager.default
            guard let python,
                  let attributes = try? files.attributesOfItem(atPath: python.resolvingSymlinksInPath().path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  files.isExecutableFile(atPath: python.path) else {
                throw ProtocolError(message: "掃描引擎的 Python 執行檔缺失或無法執行。請重新下載 Obliterator。")
            }
            let directory = files.temporaryDirectory
                .appendingPathComponent("mac-file-cleaner-\(UUID().uuidString)", isDirectory: true)
            try files.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            defer { try? files.removeItem(at: directory) }

            // Use files so large reports and error streams do not fill a pipe
            // while the background worker waits for the process.
            let input = directory.appendingPathComponent("input.json")
            let output = directory.appendingPathComponent("output.json")
            let errorOutput = directory.appendingPathComponent("stderr")
            try request.write(to: input)
            try Data().write(to: output)
            try Data().write(to: errorOutput)
            let stdin = try FileHandle(forReadingFrom: input)
            let stdout = try FileHandle(forWritingTo: output)
            let stderr = try FileHandle(forWritingTo: errorOutput)
            defer {
                try? stdin.close()
                try? stdout.close()
                try? stderr.close()
            }

            let process = Process()
            process.executableURL = python
            process.arguments = ["-I", "-B", "-u", "-X", "utf8", "-c",
                                 "import runpy, sys; folder, script = sys.argv[1:3]; sys.path.insert(0, folder); del sys.argv[1:3]; runpy.run_path(script, run_name='__main__')",
                                 script.deletingLastPathComponent().path, script.path, command]
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = stderr
            var environment = ProcessInfo.processInfo.environment
            environment.removeValue(forKey: "FILE_CLEANER_HISTORY_DIR")
            if let historyDirectory, command != "scan" {
                try files.createDirectory(
                    at: historyDirectory.deletingLastPathComponent(),
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try files.createDirectory(
                    at: historyDirectory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                environment["FILE_CLEANER_HISTORY_DIR"] = historyDirectory.path
            }
            process.environment = environment
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let details = (try? String(contentsOf: errorOutput, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw ProtocolError(message: details.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "清理引擎未能完成操作（\(process.terminationStatus)）。")
            }
            return try Data(contentsOf: output, options: [.mappedIfSafe])
        }.value
    }
}
