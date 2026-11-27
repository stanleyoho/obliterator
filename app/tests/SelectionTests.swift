import Foundation

@main
enum SelectionTests {
    static func main() {
        let a = row("a", group: "same")
        let b = row("b", group: "same")
        let c = row("c", group: "same")
        let protected = row("protected", selectable: false)
        let archive = row("archive")
        var selection = AuditSelection(rows: [a, b, c, protected, archive])

        precondition(selection.selected.isEmpty)
        precondition(selection.toggle(protected.path) == false)
        precondition(selection.toggle(a.path))
        precondition(selection.toggle(b.path))
        precondition(selection.setSelected(c.path, to: true) == false)
        precondition(selection.selected == [a.path, b.path])

        selection.keep(a.path)
        precondition(selection.selected == [b.path])
        precondition(selection.keepers["same"] == a.path)
        precondition(selection.toggle(a.path) == false)
        precondition(selection.toggle(c.path))
        precondition(selection.toggle(archive.path))
        precondition(selection.pendingRows.map(\.path) == [b.path, c.path, archive.path])
        precondition(selection.pendingBytes == 30)

        selection.removeMoved([b.path, c.path])
        precondition(selection.selected == [archive.path])
        precondition(selection.pendingBytes == 10)
        precondition(selection.toggle(a.path) == false)
        precondition(selection.rows.map(\.path) == [a.path, protected.path, archive.path])

        selection.keep(nil, in: "same")
        precondition(selection.toggle(a.path) == false)
        selection.clear()
        precondition(selection.selected.isEmpty)
        let keepOnly = row("protected-copy", group: "mixed", selectable: false)
        let removable = row("extra-copy", group: "mixed")
        var mixed = AuditSelection(rows: [keepOnly, removable])
        precondition(mixed.toggle(removable.path))
        precondition(!mixed.toggle(keepOnly.path))
        precondition(mixed.selected == [removable.path])
        print("Selection tests passed")
    }

    private static func row(_ path: String, group: String? = nil, selectable: Bool = true) -> AuditRow {
        AuditRow(path: path, bytes: 10, modified: 0, categories: [], reason: "",
                 selectable: selectable, group: group)
    }
}
