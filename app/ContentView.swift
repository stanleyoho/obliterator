import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var model: ContentModel
    @StateObject private var line = LineModel()
    @ObservedObject var updates: UpdateModel

    init(engine: EngineClient = EngineClient(), initialRoots: [String] = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path
    ], updates: UpdateModel) {
        self.updates = updates
        _model = StateObject(wrappedValue: ContentModel(engine: engine, roots: initialRoots))
    }

    var body: some View {
        VStack(spacing: 0) {
            UpdateBanner(updates: updates)
            splitView
        }
        .task { updates.start() }
    }

    private var splitView: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 235)
        } detail: {
            if model.category == .history {
                historyPane
            } else if model.category == .line {
                LineView(model: line)
            } else {
                scanPane
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 950, minHeight: 580)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Choose Folders…", systemImage: "folder", action: model.chooseFolders)
                    .disabled(model.job != nil)
                Button("Scan", systemImage: "arrow.clockwise") { model.requestScan(model.roots) }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.job != nil || model.roots.isEmpty)
            }
        }
        .sheet(item: $model.dialog) { page in
            switch page {
            case .replaceScan(let paths):
                replaceScanSheet(paths)
            case .move(let rows):
                moveSheet(rows)
            case .results(let title, let results):
                resultsSheet(title, results)
            }
        }
        .task {
            if !model.loadedHistory {
                model.loadedHistory = true
                model.loadHistory()
            }
        }
    }

    private var sidebar: some View {
        let counts = model.selection.rows.reduce(into: [String: Int]()) { counts, row in
            for category in row.categories { counts[category, default: 0] += 1 }
        }
        return List(selection: $model.category) {
            Section("File Views") {
                ForEach(FileCategory.auditCases) { item in
                    let count = item == .all ? model.selection.rows.count : counts[item.rawValue, default: 0]
                    HStack(spacing: 7) {
                        Label(item.sidebarTitle, systemImage: item.icon)
                        Spacer(minLength: 5)
                        if model.snapshot != nil {
                            Text(count.formatted())
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(item)
                    .accessibilityIdentifier("category-" + item.rawValue)
                }
            }
            Section("Cleanup") {
                Label(FileCategory.history.title, systemImage: FileCategory.history.icon)
                    .tag(FileCategory.history)
                    .accessibilityIdentifier("category-history")
            }
            Section("App Optimization") {
                Label(FileCategory.line.title, systemImage: FileCategory.line.icon)
                    .tag(FileCategory.line)
                    .accessibilityIdentifier("category-line")
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("File Cleanup")
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Scan Scope")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(model.rootDisplay)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(model.roots.joined(separator: "\n"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
        }
    }

    private var scanPane: some View {
        let rows = model.visibleRows
        return VStack(spacing: 0) {
            scanHeader(visibleCount: rows.count)
            Divider()
            if let note = model.note {
                statusBar(note, icon: "exclamationmark.circle")
                Divider()
            }
            if !model.warnings.isEmpty {
                HStack(alignment: .center, spacing: 9) {
                    Label(noticeCount(model.warnings.count), systemImage: "exclamationmark.triangle")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Menu("View Notices") {
                        ForEach(Array(model.warnings.enumerated()), id: \.offset) { _, warning in
                            Text(warning)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.orange.opacity(0.10))
                Divider()
            }
            if model.snapshot == nil && model.job == .scan {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("Scanning files").font(.headline)
                    Text(model.rootDisplay).font(.callout).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.snapshot == nil {
                ContentUnavailableView {
                    Label("Start Scanning a Folder", systemImage: "folder.badge.magnifyingglass")
                } description: {
                    Text("Scanning reads file information. When it finishes, browse the categories and tick items one by one.")
                } actions: {
                    Button("Start Scan") { model.requestScan(model.roots) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("start-scan")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    resultPane(rows)
                        .frame(minWidth: 230, maxWidth: .infinity, maxHeight: .infinity)
                    inspector
                        .frame(minWidth: 240, idealWidth: 270, maxWidth: 420, maxHeight: .infinity)
                }
            }
            Divider()
            pendingBar
        }
    }

    private func scanHeader(visibleCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text((model.category ?? .all).title).font(.title.bold())
                Spacer(minLength: 12)
                if let job = model.job {
                    ProgressView().controlSize(.small)
                    Text(job.title).font(.callout).foregroundStyle(.secondary)
                } else if model.snapshot != nil {
                    Text(itemCount(visibleCount))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("visible-count")
                }
            }
            if model.snapshot != nil {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search file name or path", text: $model.search)
                            .textFieldStyle(.plain)
                            .accessibilityIdentifier("file-search")
                        if !model.search.isEmpty {
                            Button { model.search = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.vertical, 7)
                    .padding(.horizontal, 9)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                    Menu {
                        Picker("Size", selection: $model.size) {
                            ForEach(SizeFilter.allCases) { Text($0.title).tag($0) }
                        }
                        Picker("Modified", selection: $model.recency) {
                            ForEach(DateFilter.allCases) { Text($0.title).tag($0) }
                        }
                        if model.size != .all || model.recency != .all {
                            Divider()
                            Button("Clear Filters") {
                                model.size = .all
                                model.recency = .all
                            }
                        }
                    } label: {
                        Label("Filter", systemImage: (model.size == .all && model.recency == .all)
                              ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .fixedSize()
                    Menu {
                        Picker("Sort", selection: $model.sort) {
                            ForEach(FileSort.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private func resultPane(_ rows: [AuditRow]) -> some View {
        Group {
            if rows.isEmpty {
                ContentUnavailableView {
                    Label("No matching files", systemImage: "magnifyingglass")
                } description: {
                    Text("Switch category, clear the search or rescan. Ticked items stay ticked.")
                }
            } else {
                List {
                    if model.category == .duplicate {
                        ForEach(model.duplicateBuckets(rows)) { bucket in
                            DisclosureGroup(isExpanded: Binding(
                                get: { !model.collapsedGroups.contains(bucket.id) },
                                set: { expanded in
                                    if expanded {
                                        model.collapsedGroups.remove(bucket.id)
                                    } else {
                                        model.collapsedGroups.insert(bucket.id)
                                    }
                                }
                            )) {
                                ForEach(bucket.rows) { fileRow($0) }
                            } label: {
                                let allMembers = model.selection.members(bucket.id)
                                HStack {
                                    Text(identicalCount(allMembers.count))
                                        .font(.callout.weight(.semibold))
                                    Spacer(minLength: 8)
                                    Text("\(formatBytes(bucket.rows.first?.bytes ?? 0)) per copy")
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    } else {
                        ForEach(rows, content: fileRow)
                    }
                }
                .listStyle(.plain)
                .accessibilityIdentifier("file-list")
            }
        }
    }

    private func fileRow(_ row: AuditRow) -> some View {
        let blocked = model.selection.blockReason(for: row)
        let checked = model.selection.selected.contains(row.path)
        let focused = model.focusPath == row.path
        return HStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { model.selection.selected.contains(row.path) },
                set: { value in _ = model.selection.setSelected(row.path, to: value) }
            )) {
                Text("Select \(fileName(row.path))")
            }
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(model.job != nil || blocked != nil)
            .accessibilityIdentifier("pick-" + fileName(row.path))
            .help(blocked ?? String(localized: "Add to cleanup list"))

            Button {
                model.focusPath = row.path
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: blocked != nil ? "lock.doc" : "doc")
                        .foregroundStyle(focused ? Color.accentColor : Color.secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fileName(row.path))
                            .fontWeight(checked ? .semibold : .medium)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(fileName(row.path))
                        Text(parentPath(row.path))
                            .foregroundStyle(.secondary)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Text(formatBytes(row.bytes))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("file-" + fileName(row.path))
        }
        .padding(.vertical, 4)
        .listRowBackground(focused ? Color.accentColor.opacity(0.10) : Color.clear)
    }

    private var inspector: some View {
        Group {
            if let focusPath = model.focusPath, let row = model.selection.row(focusPath) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 7) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 24, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                            Text(fileName(row.path)).font(.title3.bold())
                                .textSelection(.enabled)
                        }
                        Divider()
                        infoField("Full Path", row.path)
                        infoField("File Size", formatBytes(row.bytes))
                        infoField("Modified", Date(timeIntervalSince1970: row.modified)
                            .formatted(date: .abbreviated, time: .shortened))
                        infoField("Reason Listed", row.reason)
                        if let block = model.selection.blockReason(for: row) {
                            Label(block, systemImage: "lock")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Button("Show in Finder", systemImage: "arrow.up.forward.app") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.path)])
                        }
                        if let group = row.group, row.selectable {
                            if model.selection.keepers[group] == row.path {
                                Button("Stop Keeping This One", systemImage: "pin.slash") {
                                    model.selection.keep(nil, in: group)
                                }
                                .disabled(model.job != nil)
                            } else {
                                Button("Keep This One", systemImage: "pin") {
                                    model.selection.keep(row.path)
                                }
                                .disabled(model.job != nil)
                                .accessibilityIdentifier("keep-copy")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(15)
                }
                .accessibilityIdentifier("file-inspector")
            } else {
                VStack(spacing: 7) {
                    Image(systemName: "sidebar.right")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Select a file to see details")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(.quaternary.opacity(0.18))
    }

    private func infoField(_ label: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.callout).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var pendingBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.selection.selected.count.formatted()) selected")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .accessibilityIdentifier("pending-count")
                if !model.selection.selected.isEmpty {
                    Text("Total file size \(formatBytes(model.selection.pendingBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !model.selection.selected.isEmpty {
                Button("Deselect All") { model.selection.clear() }
                    .disabled(model.job != nil)
            }
            Button("Review Cleanup List", systemImage: "tray") {
                model.dialog = .move(model.selection.pendingRows)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.job != nil || model.selection.selected.isEmpty)
            .accessibilityIdentifier("review-selection")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.bar)
    }

    private var historyPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("History").font(.title.bold())
                Spacer()
                if model.job == .restore {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(16)
            Divider()
            if let note = model.note {
                statusBar(note, icon: "exclamationmark.circle")
                Divider()
            }
            if model.history.isEmpty {
                ContentUnavailableView("No cleanup history", systemImage: "clock.arrow.circlepath",
                                       description: Text("Items moved to the Trash can be restored one by one here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.history) { record in
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: record.restoredAt == nil ? "trash" : "arrow.uturn.backward")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(fileName(record.receipt.original)).font(.headline)
                                .lineLimit(1).truncationMode(.middle)
                            Text(record.receipt.original)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                                .help(record.receipt.original)
                        }
                        Spacer()
                        if let restored = record.restoredAt {
                            Text("Restored \(restored.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(record.movedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Restore", systemImage: "arrow.uturn.backward") {
                                model.restore(record)
                            }
                            .disabled(model.job != nil)
                        }
                    }
                    .padding(.vertical, 5)
                }
                .listStyle(.plain)
            }
        }
    }

    private func statusBar(_ text: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon).foregroundStyle(.orange)
            Text(text).font(.callout).textSelection(.enabled)
            Spacer()
            Button { model.note = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss notice")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.10))
    }

    private func moveSheet(_ rows: [AuditRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Confirm Move to Trash").font(.title2.bold())
                Text("\(itemCount(rows.count)), total file size \(formatBytes(rows.reduce(0) { $0 + $1.bytes })).")
                    .font(.callout)
                Text("Files are checked again before moving. Afterwards you can restore each one from History.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(18)
            Divider()
            List(rows) { row in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fileName(row.path)).font(.headline)
                        Text(row.path).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Text(formatBytes(row.bytes)).font(.callout.monospacedDigit())
                }
                .padding(.vertical, 4)
            }
            .listStyle(.plain)
            Divider()
            HStack {
                Spacer()
                Button("Back") { model.dialog = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive) {
                    model.dialog = nil
                    model.move(rows)
                }
                .accessibilityIdentifier("confirm-trash")
            }
            .padding(14)
        }
        .frame(width: 600, height: 410)
    }

    private func replaceScanSheet(_ roots: [String]) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Rescan?").font(.title2.bold())
            Text("Rescanning will clear the \(itemCount(model.selection.selected.count)) you ticked.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Keep Current Selection") { model.dialog = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Rescan") {
                    model.dialog = nil
                    model.runScan(roots)
                }
            }
        }
        .padding(20)
        .frame(width: 410)
    }

    private func resultsSheet(_ title: String, _ results: [ActionResult]) -> some View {
        let summary = results.reduce(into: [String: Int]()) { $0[$1.status, default: 0] += 1 }
        let detail = ["moved", "restored", "skipped", "failed"].compactMap { state in
            summary[state].map { count in String(localized: "\(statusTitle(state)): \(count)") }
        }.joined(separator: "   ")
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.title2.bold())
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .padding(18)
            Divider()
            List(Array(results.enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: statusIcon(entry.status))
                        .foregroundStyle((entry.status == "moved" || entry.status == "restored")
                                         ? Color.green : Color.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fileName(entry.path)).font(.headline)
                        Text(entry.path).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Text(entry.message).font(.callout).textSelection(.enabled)
                    }
                    Spacer()
                    Text(statusTitle(entry.status)).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            .listStyle(.plain)
            Divider()
            HStack {
                Spacer()
                if summary["moved"] != nil {
                    Button("View History") {
                        model.category = .history
                        model.dialog = nil
                    }
                }
                Button("Done") { model.dialog = nil }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 620, height: 420)
    }
}

@MainActor
private final class ContentModel: ObservableObject {
    private let engine: EngineClient
    private var historyStore = HistoryStore(directory: URL.applicationSupportDirectory
        .appendingPathComponent("MacFileCleaner", isDirectory: true))
    @Published var roots: [String]
    @Published var selection = AuditSelection()
    @Published var snapshot: Data?
    @Published var warnings: [String] = []
    @Published var category: FileCategory? = .all
    @Published var focusPath: String?
    @Published var collapsedGroups: Set<String> = []
    @Published var search = ""
    @Published var sort: FileSort = .size
    @Published var size: SizeFilter = .all
    @Published var recency: DateFilter = .all
    @Published var job: Job?
    @Published var dialog: ReviewDialog?
    @Published var note: String?
    @Published var history: [TrashRecord] = []
    @Published var loadedHistory = false

    init(engine: EngineClient, roots: [String]) {
        self.engine = engine
        self.roots = roots
    }

    var visibleRows: [AuditRow] {
        let active = category ?? .all
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date().timeIntervalSince1970
        return selection.rows.filter { row in
            (active == .all || row.categories.contains(active.rawValue))
                && (query.isEmpty || row.path.localizedStandardContains(query)
                    || row.reason.localizedStandardContains(query))
                && row.bytes >= size.minimum
                && recency.includes(row.modified, relativeTo: now)
        }.sorted(by: sort.compare)
    }

    var rootDisplay: String {
        if roots.count == 1, roots[0] == FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads").path {
            return String(localized: "Downloads")
        }
        return roots.map { fileName($0) }.joined(separator: String(localized: ", "))
    }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Folders to Scan")
        panel.prompt = String(localized: "Scan")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        if let root = roots.first { panel.directoryURL = URL(fileURLWithPath: root) }
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .OK {
                self?.requestScan(panel.urls.map(\.path))
            }
        }
        if let window = NSApplication.shared.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    func requestScan(_ roots: [String]) {
        guard !roots.isEmpty, job == nil else { return }
        if selection.selected.isEmpty {
            runScan(roots)
        } else {
            dialog = .replaceScan(roots)
        }
    }

    func runScan(_ roots: [String]) {
        guard job == nil else { return }
        self.roots = roots
        selection = AuditSelection()
        snapshot = nil
        warnings = []
        focusPath = nil
        collapsedGroups = []
        note = nil
        category = .all
        search = ""
        size = .all
        recency = .all
        job = .scan
        Task {
            defer { job = nil }
            do {
                let outcome = try await engine.scan(roots)
                selection = AuditSelection(rows: outcome.rows)
                snapshot = outcome.snapshot
                warnings = outcome.warnings
            } catch {
                note = error.localizedDescription
            }
        }
    }

    func move(_ rows: [AuditRow]) {
        guard let snapshot, job == nil else { return }
        job = .move
        note = nil
        Task {
            defer { job = nil }
            do {
                let results = try await engine.move(rows.map(\.path), snapshot: snapshot)
                let now = Date()
                let successes = results.filter { $0.status == "moved" }
                selection.removeMoved(Set(successes.map(\.path)))
                if let focusPath, selection.row(focusPath) == nil {
                    self.focusPath = nil
                }
                let newRecords = successes.compactMap { result -> TrashRecord? in
                    guard let receipt = result.receipt else { return nil }
                    return TrashRecord(receipt: receipt, movedAt: now)
                }
                if successes.count != newRecords.count {
                    note = String(localized: "Some items have no restore record. Check the Trash in Finder.")
                }
                if !newRecords.isEmpty {
                    history.insert(contentsOf: newRecords, at: 0)
                    saveHistory()
                }
                dialog = .results(String(localized: "Cleanup Results"), results)
            } catch {
                note = error.localizedDescription
            }
        }
    }

    func restore(_ record: TrashRecord) {
        guard job == nil, record.restoredAt == nil else { return }
        job = .restore
        note = nil
        Task {
            defer { job = nil }
            do {
                let results = try await engine.restore(record.receipt)
                if results.contains(where: { $0.status == "restored" }),
                   let index = history.firstIndex(where: { $0.id == record.id }) {
                    history[index].restoredAt = Date()
                    saveHistory()
                }
                dialog = .results(String(localized: "Restore Results"), results)
            } catch {
                note = error.localizedDescription
            }
        }
    }

    func loadHistory() {
        let result = historyStore.load(backupReceipts: engine.backupReceipts())
        history = result.records
        if let loadNote = result.note {
            note = loadNote
        }
    }

    func saveHistory() {
        if let failure = historyStore.save(history) {
            note = note.map { $0 + " " + failure } ?? failure
        }
    }

    func duplicateBuckets(_ rows: [AuditRow]) -> [DuplicateBucket] {
        var index: [String: Int] = [:]
        var buckets: [DuplicateBucket] = []
        for row in rows {
            guard let group = row.group else { continue }
            if let position = index[group] {
                buckets[position].rows.append(row)
            } else {
                index[group] = buckets.count
                buckets.append(DuplicateBucket(id: group, rows: [row]))
            }
        }
        return buckets
    }
}

private struct DuplicateBucket: Identifiable {
    let id: String
    var rows: [AuditRow]
}

private enum ReviewDialog: Identifiable {
    case replaceScan([String])
    case move([AuditRow])
    case results(String, [ActionResult])

    var id: String {
        switch self {
        case .replaceScan: "replace-scan"
        case .move: "review"
        case .results: "results"
        }
    }
}

private enum Job {
    case scan, move, restore
    var title: String {
        switch self {
        case .scan: String(localized: "Scanning")
        case .move: String(localized: "Moving to Trash")
        case .restore: String(localized: "Restoring")
        }
    }
}

private enum FileCategory: String, CaseIterable, Identifiable {
    case all, duplicate, large, installer, archive, ai, protected, history, line
    var id: String { rawValue }
    static let auditCases = allCases.filter { $0 != .history && $0 != .line }

    var title: String {
        switch self {
        case .all: String(localized: "All Items")
        case .duplicate: String(localized: "Duplicate Files")
        case .large: String(localized: "Large Files")
        case .installer: String(localized: "Old Installers")
        case .archive: String(localized: "Archives")
        case .ai: String(localized: "AI & Automation Artifacts")
        case .protected: String(localized: "Protected Items")
        case .history: String(localized: "History")
        case .line: "LINE"
        }
    }

    /// Sidebar is narrow (about 200 pt): the AI category uses a shorter English label there.
    var sidebarTitle: String {
        self == .ai ? String(localized: "AI & Automation") : title
    }

    var icon: String {
        switch self {
        case .all: "list.bullet"
        case .duplicate: "doc.on.doc"
        case .large: "externaldrive"
        case .installer: "shippingbox"
        case .archive: "archivebox"
        case .ai: "wand.and.stars"
        case .protected: "lock.shield"
        case .history: "clock.arrow.circlepath"
        case .line: "bubble.left.and.bubble.right"
        }
    }
}

private enum FileSort: String, CaseIterable, Identifiable {
    case size, date, name
    var id: String { rawValue }
    var title: String {
        switch self {
        case .size: String(localized: "Largest First")
        case .date: String(localized: "Recently Modified")
        case .name: String(localized: "By Name")
        }
    }

    func compare(_ left: AuditRow, _ right: AuditRow) -> Bool {
        if self == .size, left.bytes != right.bytes { return left.bytes > right.bytes }
        if self == .date, left.modified != right.modified { return left.modified > right.modified }
        let nameOrder = fileName(left.path).localizedStandardCompare(fileName(right.path))
        return nameOrder == .orderedSame ? left.path < right.path : nameOrder == .orderedAscending
    }
}

private enum SizeFilter: String, CaseIterable, Identifiable {
    case all, oneMB, hundredMB, oneGB
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: String(localized: "Any Size")
        case .oneMB: String(localized: "At least 1 MB")
        case .hundredMB: String(localized: "At least 100 MB")
        case .oneGB: String(localized: "At least 1 GB")
        }
    }

    var minimum: Int64 {
        switch self {
        case .all: 0
        case .oneMB: 1_000_000
        case .hundredMB: 100_000_000
        case .oneGB: 1_000_000_000
        }
    }
}

private enum DateFilter: String, CaseIterable, Identifiable {
    case all, lastWeek, older
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: String(localized: "Any Date")
        case .lastWeek: String(localized: "Last 7 Days")
        case .older: String(localized: "At least 90 Days Ago")
        }
    }

    func includes(_ timestamp: Double, relativeTo now: Double) -> Bool {
        switch self {
        case .all: true
        case .lastWeek: timestamp >= now - 7 * 86_400
        case .older: timestamp <= now - 90 * 86_400
        }
    }
}

private func formatBytes(_ count: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}

private func fileName(_ path: String) -> String {
    URL(fileURLWithPath: path).lastPathComponent
}

private func parentPath(_ path: String) -> String {
    URL(fileURLWithPath: path).deletingLastPathComponent().path
}

private func itemCount(_ count: Int) -> String {
    count == 1 ? String(localized: "1 item") : String(localized: "\(count.formatted()) items")
}

private func identicalCount(_ count: Int) -> String {
    count == 1 ? String(localized: "1 identical file") : String(localized: "\(count.formatted()) identical files")
}

private func noticeCount(_ count: Int) -> String {
    count == 1 ? String(localized: "Scan has 1 notice") : String(localized: "Scan has \(count.formatted()) notices")
}

private func statusTitle(_ value: String) -> String {
    switch value {
    case "moved": String(localized: "Moved to Trash")
    case "restored": String(localized: "Restored")
    case "skipped": String(localized: "Skipped")
    default: String(localized: "Failed")
    }
}

private func statusIcon(_ value: String) -> String {
    switch value {
    case "moved", "restored": "checkmark.circle.fill"
    case "skipped": "minus.circle"
    default: "exclamationmark.circle"
    }
}
