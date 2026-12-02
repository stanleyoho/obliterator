import Foundation

@main
@MainActor
enum HistoryTests {
    static let files = FileManager.default
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    static let corrupt = Data("{broken history".utf8)
    static let receipt = Receipt(original: "/example/new", trash: "/trash/new", identity: [1, 2])
    static let previous = TrashRecord(
        receipt: Receipt(original: "/example/old", trash: "/trash/old", identity: [1, 3]),
        movedAt: Date(timeIntervalSinceReferenceDate: 100),
        restoredAt: Date(timeIntervalSinceReferenceDate: 200)
    )

    static func main() throws {
        try testCorruptHistoryWithBackup()
        try testCorruptHistoryWithoutBackup()
        try testFailedRenameDisablesWrites()
        try testUnreadableHistoryDisablesWrites()
        try testDanglingHistorySymlinkDisablesWrites()
        try testMissingHistoryWithBackup()
        try testMergePreservesRestoredHistory()
        try testExistingBackupDoesNotRewriteHistory()
        try testCorruptArchiveNameCollision()
        print("History tests passed")
    }

    static func testCorruptHistoryWithBackup() throws {
        try withHistory { directory, url, store in
            try corrupt.write(to: url)
            let result = store.load(backupReceipts: [receipt])
            let name = archiveName()
            try expectBytes(corrupt, at: directory.appendingPathComponent(name))
            try expectRecoveredReceipt(at: url)
            precondition(result.note?.contains(name) == true)
            precondition(result.note?.contains("1 record") == true)
        }
    }

    static func testCorruptHistoryWithoutBackup() throws {
        try withHistory { directory, url, store in
            try corrupt.write(to: url)
            let result = store.load(backupReceipts: [])
            let archive = directory.appendingPathComponent(archiveName())
            precondition(result.records.isEmpty)
            precondition(result.note?.contains("0 records") == true)
            try expectBytes(corrupt, at: archive)
            precondition(!files.fileExists(atPath: url.path))
            precondition(store.save([TrashRecord(receipt: receipt, movedAt: now)]) == nil)
            try expectRecoveredReceipt(at: url)
            try expectBytes(corrupt, at: archive)
        }
    }

    static func testFailedRenameDisablesWrites() throws {
        try withHistory { directory, url, store in
            try corrupt.write(to: url)
            try setMode(0o500, at: directory)
            defer { try! setMode(0o700, at: directory) }
            let result = store.load(backupReceipts: [receipt])
            precondition(!store.isWritable)
            precondition(result.records.map(\.receipt) == [receipt])
            precondition(result.note?.contains("could not be set aside") == true)
            precondition(result.note?.contains("Finder") == true)
            try expectBytes(corrupt, at: url)
            try setMode(0o700, at: directory)
            precondition(store.save([previous]) == HistoryStore.writeFailureNote)
            try expectBytes(corrupt, at: url)
        }
    }

    static func testUnreadableHistoryDisablesWrites() throws {
        try withHistory { directory, url, store in
            try corrupt.write(to: url)
            try setMode(0o000, at: url)
            defer { try! setMode(0o600, at: url) }
            let result = store.load(backupReceipts: [receipt])
            precondition(!store.isWritable)
            precondition(result.records.map(\.receipt) == [receipt])
            precondition(result.note?.contains("could not be read") == true)
            precondition(result.note?.contains("Finder") == true)
            let names = try files.contentsOfDirectory(atPath: directory.path)
            precondition(names == [url.lastPathComponent])
            try setMode(0o600, at: url)
            precondition(store.save([previous]) == HistoryStore.writeFailureNote)
            try expectBytes(corrupt, at: url)
        }
    }

    static func testDanglingHistorySymlinkDisablesWrites() throws {
        try withHistory { _, url, store in
            let target = "missing-history.json"
            try files.createSymbolicLink(atPath: url.path, withDestinationPath: target)
            let result = store.load(backupReceipts: [receipt])
            precondition(!store.isWritable, "A dangling history symlink must disable writes")
            precondition(result.records.map(\.receipt) == [receipt])
            precondition(result.note?.contains("could not be read") == true)
            precondition(result.note?.contains("Finder") == true)
            let targetAfterLoad = try files.destinationOfSymbolicLink(atPath: url.path)
            precondition(targetAfterLoad == target)
            let saveNote = store.save([previous])
            precondition(saveNote == HistoryStore.writeFailureNote)
            let targetAfterSave = try files.destinationOfSymbolicLink(atPath: url.path)
            precondition(targetAfterSave == target)
        }
    }

    static func testMissingHistoryWithBackup() throws {
        try withHistory { directory, _, _ in
            let subdirectory = directory.appendingPathComponent("new", isDirectory: true)
            let url = subdirectory.appendingPathComponent("trash-receipts.json")
            var store = HistoryStore(directory: subdirectory, now: { now })
            let result = store.load(backupReceipts: [receipt])
            precondition(result.note == nil)
            try expectRecoveredReceipt(at: url)
            let fileMode = try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            let directoryMode = try files.attributesOfItem(atPath: subdirectory.path)[.posixPermissions] as? Int
            precondition(fileMode == 0o600)
            precondition(directoryMode == 0o700)
        }
    }

    static func testMergePreservesRestoredHistory() throws {
        try withHistory { _, url, store in
            try JSONEncoder().encode([previous]).write(to: url)
            let first = Receipt(original: "/example/first", trash: "/trash/first", identity: [1, 4])
            let result = store.load(backupReceipts: [receipt, previous.receipt, first, receipt])
            precondition(result.note == nil)
            for records in [result.records, try readRecords(at: url)] {
                precondition(records.map(\.receipt) == [first, receipt, previous.receipt])
                precondition(records[0].movedAt == now && records[1].movedAt == now)
                precondition(records[2].id == previous.id)
                precondition(records[2].movedAt == previous.movedAt)
                precondition(records[2].restoredAt == previous.restoredAt)
            }
        }
    }

    static func testExistingBackupDoesNotRewriteHistory() throws {
        try withHistory { _, url, store in
            let encoded = try JSONEncoder().encode([previous])
            let original = encoded + Data("\n".utf8)
            try original.write(to: url)
            let result = store.load(backupReceipts: [previous.receipt])
            precondition(result.records.map(\.id) == [previous.id])
            precondition(result.note == nil)
            try expectBytes(original, at: url)
        }
    }

    static func testCorruptArchiveNameCollision() throws {
        try withHistory { directory, url, store in
            let name = archiveName()
            let existing = directory.appendingPathComponent(name)
            let priorBytes = Data("previous archive".utf8)
            try priorBytes.write(to: existing)
            try corrupt.write(to: url)
            let result = store.load(backupReceipts: [])
            precondition(result.note?.contains(name + "-2") == true)
            try expectBytes(priorBytes, at: existing)
            try expectBytes(corrupt, at: directory.appendingPathComponent(name + "-2"))
        }
    }

    static func withHistory(_ test: (URL, URL, inout HistoryStore) throws -> Void) throws {
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try! files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("trash-receipts.json")
        var store = HistoryStore(directory: directory, now: { now })
        try test(directory, url, &store)
    }

    static func archiveName() -> String {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents(in: .current, from: now)
        let stamp = String(format: "%04d%02d%02d-%02d%02d%02d",
                           parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!)
        return "trash-receipts.json.corrupt-" + stamp
    }

    static func setMode(_ mode: Int, at url: URL) throws {
        try files.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    static func expectBytes(_ expected: Data, at url: URL) throws {
        let actual = try Data(contentsOf: url)
        precondition(actual == expected)
    }

    static func readRecords(at url: URL) throws -> [TrashRecord] {
        try JSONDecoder().decode([TrashRecord].self, from: Data(contentsOf: url))
    }

    static func expectRecoveredReceipt(at url: URL) throws {
        let records = try readRecords(at: url)
        precondition(records.map(\.receipt) == [receipt])
        precondition(records[0].movedAt == now)
        precondition(records[0].restoredAt == nil)
    }
}
