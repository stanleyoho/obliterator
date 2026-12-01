import Foundation

struct TrashRecord: Codable, Identifiable {
    var id = UUID()
    let receipt: Receipt
    let movedAt: Date
    var restoredAt: Date?
}

struct HistoryStore {
    static let writeFailureNote = "操作紀錄無法寫入。這次開啟 App 期間仍可在操作紀錄中還原。"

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
                    note = "操作紀錄檔無法另存。這次開啟 App 期間不會寫入紀錄檔，請在 Finder 的垃圾桶中確認。"
                }
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && historyItemIsMissing() {
            // A new installation may not have a history file yet.
        } catch {
            isWritable = false
            note = "操作紀錄檔無法讀取。這次開啟 App 期間不會寫入紀錄檔，請在 Finder 的垃圾桶中確認。"
        }

        let existing = Set(records.map(\.receipt))
        let recovered = Set(backupReceipts).subtracting(existing)
        if !recovered.isEmpty {
            let movedAt = now()
            records.insert(contentsOf: recovered.sorted { $0.original < $1.original }
                .map { TrashRecord(receipt: $0, movedAt: movedAt) }, at: 0)
        }

        if let archiveName {
            note = "已將無法解碼的操作紀錄另存為 \(archiveName)，並從備援回條重建 \(recovered.count) 筆紀錄。"
        }
        if isWritable, !recovered.isEmpty, let failure = save(records) {
            note = note.map { $0 + " " + failure } ?? failure
        }
        return (records, note)
    }

    func save(_ records: [TrashRecord]) -> String? {
        guard isWritable else { return Self.writeFailureNote }
        do {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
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
