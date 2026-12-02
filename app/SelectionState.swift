import Foundation

struct AuditSelection {
    private(set) var rows: [AuditRow]
    private(set) var selected: Set<String> = []
    private(set) var keepers: [String: String] = [:]
    private var byPath: [String: AuditRow]
    private var byGroup: [String: [AuditRow]]

    init(rows: [AuditRow] = []) {
        self.rows = rows
        self.byPath = Dictionary(rows.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        self.byGroup = Dictionary(grouping: rows.filter { $0.group != nil }, by: { $0.group ?? "" })
    }

    var pendingRows: [AuditRow] { rows.filter { selected.contains($0.path) } }
    var pendingBytes: Int64 { pendingRows.reduce(0) { $0 + $1.bytes } }

    func row(_ path: String) -> AuditRow? {
        byPath[path]
    }

    func members(_ group: String) -> [AuditRow] {
        byGroup[group, default: []]
    }

    func blockReason(for row: AuditRow) -> String? {
        if !row.selectable {
            return String(localized: "Protected, or needs a separate check")
        }
        guard let group = row.group else { return nil }
        if keepers[group] == row.path {
            return String(localized: "You chose to keep this one")
        }
        if !selected.contains(row.path),
           !members(group).contains(where: {
               $0.path != row.path && !selected.contains($0.path)
           }) {
            return String(localized: "Keep at least one verifiable copy in each group")
        }
        return nil
    }

    @discardableResult
    mutating func toggle(_ path: String) -> Bool {
        setSelected(path, to: !selected.contains(path))
    }

    @discardableResult
    mutating func setSelected(_ path: String, to value: Bool) -> Bool {
        guard let row = byPath[path] else { return false }
        if value {
            guard blockReason(for: row) == nil else { return false }
            selected.insert(path)
        } else {
            selected.remove(path)
        }
        return true
    }

    mutating func keep(_ path: String?, in group: String? = nil) {
        guard let path else {
            if let group { keepers.removeValue(forKey: group) }
            return
        }
        guard let row = byPath[path], let group = row.group, row.selectable else { return }
        selected.remove(path)
        keepers[group] = path
    }

    mutating func removeMoved(_ paths: Set<String>) {
        rows.removeAll { paths.contains($0.path) }
        selected.subtract(paths)
        keepers = keepers.filter { !paths.contains($0.value) }
        for path in paths { byPath.removeValue(forKey: path) }
        byGroup = Dictionary(grouping: rows.filter { $0.group != nil }, by: { $0.group ?? "" })
    }

    mutating func clear() {
        selected.removeAll()
    }
}
