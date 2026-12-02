import Foundation

struct TrashRecord: Codable, Identifiable {
    var id = UUID()
    let receipt: Receipt
    let movedAt: Date
    var restoredAt: Date?
}

struct HistoryStore {
    static var writeFailureNote: String {
        String(localized: "History could not be written. While the app stays open you can still restore from History.")
    }

    private let url: URL
    private let now: () -> Date
    private let files = FileManager.default
    private(set) var isWritable = true

    init(directory: URL, now: @escaping () -> Date = Date.init) {
        url = directory.appendingPathComponent("trash-receipts.json")
        self.now = now
    }

    mutating func load(backupReceipts: [Receipt]) -> (records: [TrashRecord], note: String?) {
        var records: [TrashRecord] = []
        var archiveName: String?
        var note: String?
        do {
            let data = try Data(contentsOf: url)
            do {
                records = try JSONDecoder().decode([TrashRecord].self, from: data)
            } catch {
                do {
                    archiveName = try archiveCorruptFile()
                } catch {
                    isWritable = false
                    note = String(localized: "The history file could not be set aside. History will not be written while the app stays open. Check the Trash in Finder.")
                }
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && historyItemIsMissing() {
            // A new installation may not have a history file yet.
        } catch {
            isWritable = false
            note = String(localized: "The history file could not be read. History will not be written while the app stays open. Check the Trash in Finder.")
        }

        let existing = Set(records.map(\.receipt))
        let recovered = Set(backupReceipts).subtracting(existing)
        if !recovered.isEmpty {
            let movedAt = now()
            records.insert(contentsOf: recovered.sorted { $0.original < $1.original }
                .map { TrashRecord(receipt: $0, movedAt: movedAt) }, at: 0)
        }

        if let archiveName {
            let rebuilt = recovered.count == 1 ? String(localized: "1 record") : String(localized: "\(recovered.count) records")
            note = String(localized: "Saved the undecodable history as \(archiveName) and rebuilt \(rebuilt) from backup receipts.")
        }
        if isWritable, !recovered.isEmpty, let failure = save(records) {
            note = note.map { $0 + " " + failure } ?? failure
        }
        return (records, note)
    }

    func save(_ records: [TrashRecord]) -> String? {
        guard isWritable else { return Self.writeFailureNote }
        do {
            let directory = url.deletingLastPathComponent()
            try PrivateDirectory.secure(directory, parents: directory.deletingLastPathComponent())
            try JSONEncoder().encode(records).write(to: url, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return nil
        } catch {
            return Self.writeFailureNote
        }
    }

    private func historyItemIsMissing() -> Bool {
        do {
            // Inspect the directory entry itself, including a dangling symbolic link.
            _ = try files.attributesOfItem(atPath: url.path)
            return false
        } catch let error as CocoaError {
            return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
        } catch {
            return false
        }
    }

    private func archiveCorruptFile() throws -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let baseName = url.lastPathComponent + ".corrupt-" + formatter.string(from: now())
        let directory = url.deletingLastPathComponent()
        var suffix = 1
        while true {
            let name = suffix == 1 ? baseName : "\(baseName)-\(suffix)"
            do {
                try files.moveItem(at: url, to: directory.appendingPathComponent(name))
                return name
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                suffix += 1
            }
        }
    }
}
