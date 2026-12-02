import Foundation

@main
@MainActor
enum EnginePrivacyTests {
    static let files = FileManager.default
    static let receipt = Receipt(original: "/example/a", trash: "/trash/a", identity: [1, 2])

    static func main() async throws {
        try await testTightensExistingFolders()
        try await testSymlinkReceiptsRefused()
        try await testDanglingReceiptsRefused()
        try testHistoryStoreTightens()
        try testHistoryStoreSymlinkRefused()
        try await testEngineTempDirectoryRemoved()
        print("EnginePrivacyTests OK")
    }

    // MARK: helpers

    static func makeRoot() throws -> URL {
        let root = files.temporaryDirectory.appendingPathComponent("ob-privacy-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return root
    }

    static func mode(_ url: URL) throws -> Int {
        (try files.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue & 0o777
    }

    static func makeDirectory(_ url: URL, mode: Int) throws {
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        try files.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// Fake python: writes a marker file next to itself, answers with an empty result list.
    static func fakePython(in root: URL, exitCode: Int32 = 0) throws -> (python: URL, marker: URL, stdinPath: URL) {
        let marker = root.appendingPathComponent("python-ran-\(UUID().uuidString)")
        let python = root.appendingPathComponent("fake-python-\(UUID().uuidString)")
        let stdinPath = root.appendingPathComponent("stdin-path-\(UUID().uuidString)")
        let record = "/usr/sbin/lsof -a -p $$ -d 0 -Fn | sed -n 's/^n//p' > '\(stdinPath.path)'"
        let script = exitCode == 0
            ? "#!/bin/sh\ntouch '\(marker.path)'\n\(record)\necho '{\"results\":[]}'\n"
            : "#!/bin/sh\ntouch '\(marker.path)'\n\(record)\necho boom >&2\nexit \(exitCode)\n"
        try script.write(to: python, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        return (python, marker, stdinPath)
    }

    static func client(_ python: URL, history: URL) -> EngineClient {
        EngineClient(python: python, script: URL(fileURLWithPath: "/nonexistent/app_engine.py"), historyDirectory: history)
    }

    // MARK: (a) existing 0755 folders are tightened

    static func testTightensExistingFolders() async throws {
        let root = try makeRoot()
        defer { try? files.removeItem(at: root) }
        let app = root.appendingPathComponent("MacFileCleaner")
        let receipts = app.appendingPathComponent("Receipts")
        try makeDirectory(app, mode: 0o755)
        try makeDirectory(receipts, mode: 0o755)
        let fake = try fakePython(in: root)
        _ = try await client(fake.python, history: receipts).restore(receipt)
        let appMode = try mode(app), receiptsMode = try mode(receipts)
        precondition(appMode == 0o700, "MacFileCleaner mode \(appMode)")
        precondition(receiptsMode == 0o700, "Receipts mode \(receiptsMode)")
        precondition(files.fileExists(atPath: fake.marker.path), "fake python did not run")
    }

    // MARK: (b) symlinked Receipts is refused

    static func testSymlinkReceiptsRefused() async throws {
        let root = try makeRoot()
        defer { try? files.removeItem(at: root) }
        let app = root.appendingPathComponent("MacFileCleaner")
        let target = root.appendingPathComponent("elsewhere")
        try makeDirectory(app, mode: 0o700)
        try makeDirectory(target, mode: 0o755)
        let receipts = app.appendingPathComponent("Receipts")
        try files.createSymbolicLink(at: receipts, withDestinationURL: target)
        let fake = try fakePython(in: root)
        do {
            _ = try await client(fake.python, history: receipts).restore(receipt)
            preconditionFailure("restore should have thrown")
        } catch {
            precondition(error.localizedDescription.contains("history folder is not safe"), "\(error.localizedDescription)")
        }
        precondition(!files.fileExists(atPath: fake.marker.path), "fake python must not run")
        let targetMode = try mode(target)
        precondition(targetMode == 0o755, "link target mode changed to \(targetMode)")
    }

    // MARK: (c) dangling Receipts link is refused, target not created

    static func testDanglingReceiptsRefused() async throws {
        let root = try makeRoot()
        defer { try? files.removeItem(at: root) }
        let app = root.appendingPathComponent("MacFileCleaner")
        try makeDirectory(app, mode: 0o700)
        let target = root.appendingPathComponent("nowhere")
        let receipts = app.appendingPathComponent("Receipts")
        try files.createSymbolicLink(at: receipts, withDestinationURL: target)
        let fake = try fakePython(in: root)
        do {
            _ = try await client(fake.python, history: receipts).restore(receipt)
            preconditionFailure("restore should have thrown")
        } catch {
            precondition(error.localizedDescription.contains("history folder is not safe"), "\(error.localizedDescription)")
        }
        precondition(!files.fileExists(atPath: target.path), "dangling target was created")
        precondition(!files.fileExists(atPath: fake.marker.path), "fake python must not run")
    }

    // MARK: (d) HistoryStore tightens and writes 0600

    static func testHistoryStoreTightens() throws {
        let root = try makeRoot()
        defer { try? files.removeItem(at: root) }
        let directory = root.appendingPathComponent("MacFileCleaner")
        try makeDirectory(directory, mode: 0o755)
        let store = HistoryStore(directory: directory)
        precondition(store.save([TrashRecord(receipt: receipt, movedAt: Date())]) == nil)
        let directoryMode = try mode(directory)
        let fileMode = try mode(directory.appendingPathComponent("trash-receipts.json"))
        precondition(directoryMode == 0o700, "directory mode \(directoryMode)")
        precondition(fileMode == 0o600, "file mode \(fileMode)")
    }

    // MARK: (e) HistoryStore refuses a symlinked folder

    static func testHistoryStoreSymlinkRefused() throws {
        let root = try makeRoot()
        defer { try? files.removeItem(at: root) }
        let target = root.appendingPathComponent("elsewhere")
        try makeDirectory(target, mode: 0o755)
        let directory = root.appendingPathComponent("MacFileCleaner")
        try files.createSymbolicLink(at: directory, withDestinationURL: target)
        let store = HistoryStore(directory: directory)
        precondition(store.save([TrashRecord(receipt: receipt, movedAt: Date())]) == HistoryStore.writeFailureNote)
        precondition(!files.fileExists(atPath: target.appendingPathComponent("trash-receipts.json").path))
        let targetMode = try mode(target)
        precondition(targetMode == 0o755)
    }

    // MARK: (f) engine temp folder removed after success and failure

    /// The fake python records the path of its own stdin (input.json inside the engine's temp
    /// folder); that folder must be gone after the call. Unaffected by other processes' temp files.
    static func expectTempRemoved(_ stdinPath: URL, _ phase: String) throws {
        let recorded = try String(contentsOf: stdinPath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(recorded.contains("/mac-file-cleaner-") && recorded.hasSuffix("/input.json"),
                     "unexpected stdin path after \(phase): \(recorded)")
        let folder = URL(fileURLWithPath: recorded).deletingLastPathComponent().path
        precondition(!files.fileExists(atPath: folder), "temp folder left after \(phase): \(folder)")
    }

    static func testEngineTempDirectoryRemoved() async throws {
        let root = try makeRoot()
        defer { try? files.removeItem(at: root) }
        let history = root.appendingPathComponent("MacFileCleaner/Receipts")
        let ok = try fakePython(in: root)
        _ = try await client(ok.python, history: history).restore(receipt)
        try expectTempRemoved(ok.stdinPath, "success")
        let bad = try fakePython(in: root, exitCode: 1)
        do {
            _ = try await client(bad.python, history: history).restore(receipt)
            preconditionFailure("restore should have failed")
        } catch {
            precondition(error.localizedDescription.contains("boom"), "\(error.localizedDescription)")
        }
        try expectTempRemoved(bad.stdinPath, "failure")
    }
}
