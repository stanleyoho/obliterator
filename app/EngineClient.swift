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

/// Folders that hold operation history must be private to the current user.
/// Missing folders are created as 0700. An existing real folder owned by the current user is
/// tightened to 0700. Symbolic links (including dangling ones), non-folders and folders owned
/// by someone else are refused. The check opens the folder with O_NOFOLLOW and works on the
/// descriptor, so a swap after the check cannot redirect the chmod.
enum PrivateDirectory {
    struct Failure: LocalizedError {
        let path: String
        var errorDescription: String? {
            String(localized: "The history folder is not safe and was refused: \(path). Make sure it is a regular folder you own, not a shortcut or a folder owned by someone else.")
        }
    }

    static func secure(_ url: URL) throws {
        let path = url.path
        var info = stat()
        if lstat(path, &info) != 0 {
            guard errno == ENOENT else { throw Failure(path: path) }
            if mkdir(path, 0o700) != 0 && errno != EEXIST { throw Failure(path: path) }
        }
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Failure(path: path) }
        defer { close(descriptor) }
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid() else { throw Failure(path: path) }
        if info.st_mode & 0o077 != 0, fchmod(descriptor, 0o700) != 0 { throw Failure(path: path) }
    }

    /// Secures `url` after making sure its own parent chain exists.
    static func secure(_ url: URL, parents: URL) throws {
        try FileManager.default.createDirectory(
            at: parents, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try secure(url)
    }
}

/// Language the engine writes its messages in: Traditional Chinese only when that is the
/// app's first preferred localization; everything else (including an empty list) is English.
enum EngineLanguage {
    static func code(preferred: [String]) -> String {
        guard let first = preferred.first, first == "zh-Hant" || first.hasPrefix("zh-Hant-") else { return "en" }
        return "zh-Hant"
    }

    static var current: String { code(preferred: Bundle.main.preferredLocalizations) }
}

/// JSON request bodies sent to the engine. Every request carries `"lang"`.
enum EngineRequest {
    static func scan(roots: [String], lang: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["roots": roots, "lang": lang])
    }

    static func move(paths: [String], snapshot: Data, lang: String) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: snapshot)
        return try JSONSerialization.data(withJSONObject: ["paths": paths, "snapshot": object, "lang": lang])
    }

    static func restore(receipt: Receipt, lang: String) throws -> Data {
        struct Request: Encodable {
            let receipt: Receipt
            let lang: String
        }
        return try JSONEncoder().encode(Request(receipt: receipt, lang: lang))
    }
}

struct EngineClient: Sendable {
    private let python: URL?
    private let script: URL
    private let historyDirectory: URL?
    private let language: String

    init(bundle: Bundle = .main, historyDirectory: URL? = nil, language: String = EngineLanguage.current) {
        self.python = Self.bundledPython(in: bundle)
        self.script = bundle.bundleURL.appendingPathComponent("Contents/Resources/app_engine.py")
        self.historyDirectory = historyDirectory
        self.language = language
    }

    init(python: URL?, script: URL? = nil, historyDirectory: URL? = nil, language: String = EngineLanguage.current) {
        self.python = python ?? Self.bundledPython(in: .main)
        self.script = script ?? Bundle.main.url(forResource: "app_engine", withExtension: "py")
            ?? URL(fileURLWithPath: "app_engine.py")
        self.historyDirectory = historyDirectory
        self.language = language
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
        let request = try EngineRequest.scan(roots: roots, lang: language)
        let data = try await run("scan", request)
        let response = try JSONDecoder().decode(ScanResponse.self, from: data)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let snapshot = object?["snapshot"], JSONSerialization.isValidJSONObject(snapshot) else {
            throw ProtocolError(message: String(localized: "The scan result is missing its file check data. Please scan again."))
        }
        return AuditOutcome(
            rows: response.rows,
            warnings: response.warnings,
            snapshot: try JSONSerialization.data(withJSONObject: snapshot)
        )
    }

    func move(_ paths: [String], snapshot: Data) async throws -> [ActionResult] {
        let request = try EngineRequest.move(paths: paths, snapshot: snapshot, lang: language)
        return try await action("move", request)
    }

    func restore(_ receipt: Receipt) async throws -> [ActionResult] {
        let request = try EngineRequest.restore(receipt: receipt, lang: language)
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
                throw ProtocolError(message: String(localized: "The scan engine's Python program is missing or cannot run. Please download Obliterator again."))
            }
            if let historyDirectory, command != "scan" {
                let parent = historyDirectory.deletingLastPathComponent()
                try PrivateDirectory.secure(parent, parents: parent.deletingLastPathComponent())
                try PrivateDirectory.secure(historyDirectory)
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
                environment["FILE_CLEANER_HISTORY_DIR"] = historyDirectory.path
            }
            process.environment = environment
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let details = (try? String(contentsOf: errorOutput, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw ProtocolError(message: details.flatMap { $0.isEmpty ? nil : $0 }
                    ?? String(localized: "The cleanup engine could not finish (exit status \(Int(process.terminationStatus)))."))
            }
            return try Data(contentsOf: output, options: [.mappedIfSafe])
        }.value
    }
}
