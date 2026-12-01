import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var model: ContentModel
    @StateObject private var line = LineModel()

    init(engine: EngineClient = EngineClient(), initialRoots: [String] = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path
    ]) {
        _model = StateObject(wrappedValue: ContentModel(engine: engine, roots: initialRoots))
    }

    var body: some View {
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
                Button("選擇資料夾…", systemImage: "folder", action: model.chooseFolders)
                    .disabled(model.job != nil)
                Button("掃描", systemImage: "arrow.clockwise") { model.requestScan(model.roots) }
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
            Section("檔案檢視") {
                ForEach(FileCategory.auditCases) { item in
                    let count = item == .all ? model.selection.rows.count : counts[item.rawValue, default: 0]
                    HStack(spacing: 7) {
                        Label(item.title, systemImage: item.icon)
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
            Section("清理") {
                Label(FileCategory.history.title, systemImage: FileCategory.history.icon)
                    .tag(FileCategory.history)
                    .accessibilityIdentifier("category-history")
            }
            Section("App 優化") {
                Label(FileCategory.line.title, systemImage: FileCategory.line.icon)
                    .tag(FileCategory.line)
                    .accessibilityIdentifier("category-line")
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("檔案整理")
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("掃描範圍")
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
                    Label("掃描有 \(model.warnings.count) 項提示", systemImage: "exclamationmark.triangle")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Menu("查看提示") {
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
                    Text("正在掃描檔案").font(.headline)
                    Text(model.rootDisplay).font(.callout).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.snapshot == nil {
                ContentUnavailableView {
                    Label("開始掃描資料夾", systemImage: "folder.badge.magnifyingglass")
                } description: {
                    Text("掃描會讀取檔案資訊，完成後可查看類別並逐項勾選。")
                } actions: {
                    Button("開始掃描") { model.requestScan(model.roots) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("start-scan")
                }
            } else {
                HSplitView {
                    resultPane(rows)
                        .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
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
                    Text("\(visibleCount.formatted()) 個項目")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("visible-count")
                }
            }
            if model.snapshot != nil {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜尋檔名或路徑", text: $model.search)
                            .textFieldStyle(.plain)
                            .accessibilityIdentifier("file-search")
                        if !model.search.isEmpty {
                            Button { model.search = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除搜尋")
                        }
                    }
                    .padding(.vertical, 7)
                    .padding(.horizontal, 9)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                    Menu {
                        Picker("大小", selection: $model.size) {
                            ForEach(SizeFilter.allCases) { Text($0.title).tag($0) }
                        }
                        Picker("修改時間", selection: $model.recency) {
                            ForEach(DateFilter.allCases) { Text($0.title).tag($0) }
                        }
                        if model.size != .all || model.recency != .all {
                            Divider()
                            Button("清除篩選") {
                                model.size = .all
                                model.recency = .all
                            }
                        }
                    } label: {
                        Label("篩選", systemImage: (model.size == .all && model.recency == .all)
                              ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .fixedSize()
                    Menu {
                        Picker("排序", selection: $model.sort) {
                            ForEach(FileSort.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Label("排序", systemImage: "arrow.up.arrow.down")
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
                    Label("沒有符合條件的檔案", systemImage: "magnifyingglass")
                } description: {
                    Text("可以切換分類、清除搜尋或重新掃描。已勾選的項目仍保留。")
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
                                    Text("\(allMembers.count) 份相同檔案")
                                        .font(.callout.weight(.semibold))
                                    Spacer(minLength: 8)
                                    Text("\(formatBytes(bucket.rows.first?.bytes ?? 0))／份")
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
                Text("選取 \(fileName(row.path))")
            }
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(model.job != nil || blocked != nil)
            .accessibilityIdentifier("pick-" + fileName(row.path))
            .help(blocked ?? "加入待清理清單")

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
                        infoField("完整路徑", row.path)
                        infoField("檔案大小", formatBytes(row.bytes))
                        infoField("修改時間", Date(timeIntervalSince1970: row.modified)
                            .formatted(date: .abbreviated, time: .shortened))
                        infoField("列入原因", row.reason)
                        if let block = model.selection.blockReason(for: row) {
                            Label(block, systemImage: "lock")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Button("在 Finder 中顯示", systemImage: "arrow.up.forward.app") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.path)])
                        }
                        if let group = row.group, row.selectable {
                            if model.selection.keepers[group] == row.path {
                                Button("取消指定保留", systemImage: "pin.slash") {
                                    model.selection.keep(nil, in: group)
                                }
                                .disabled(model.job != nil)
                            } else {
                                Button("保留這一份", systemImage: "pin") {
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
                    Text("選取檔案以查看詳細資訊")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(.quaternary.opacity(0.18))
    }

    private func infoField(_ label: String, _ value: String) -> some View {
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
                Text("\(model.selection.selected.count.formatted()) 個已勾選")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .accessibilityIdentifier("pending-count")
                if !model.selection.selected.isEmpty {
                    Text("檔案大小共 \(formatBytes(model.selection.pendingBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !model.selection.selected.isEmpty {
                Button("取消全部勾選") { model.selection.clear() }
                    .disabled(model.job != nil)
            }
            Button("檢視待清理項目", systemImage: "tray") {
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
                Text("操作紀錄").font(.title.bold())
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
                ContentUnavailableView("暫無清理紀錄", systemImage: "clock.arrow.circlepath",
                                       description: Text("移到垃圾桶的項目會在這裡提供個別還原。"))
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
                            Text("已還原 \(restored.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(record.movedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("還原", systemImage: "arrow.uturn.backward") {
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
                .accessibilityLabel("關閉提示")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.10))
    }

    private func moveSheet(_ rows: [AuditRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text("確認移到垃圾桶").font(.title2.bold())
                Text("共 \(rows.count) 個項目，檔案大小 \(formatBytes(rows.reduce(0) { $0 + $1.bytes }))。")
                    .font(.callout)
                Text("移動前會再核對檔案。完成後可在操作紀錄個別還原。")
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
                Button("返回") { model.dialog = nil }
                    .keyboardShortcut(.cancelAction)
                Button("移到垃圾桶", role: .destructive) {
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
            Text("要重新掃描嗎？").font(.title2.bold())
            Text("重新掃描會清除這次勾選的 \(model.selection.selected.count) 個項目。")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("保留目前選取") { model.dialog = nil }
                    .keyboardShortcut(.cancelAction)
                Button("重新掃描") {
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
            summary[state].map { "\(statusTitle(state)) \($0) 項" }
        }.joined(separator: "　")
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
                    Button("查看操作紀錄") {
                        model.category = .history
                        model.dialog = nil
                    }
                }
                Button("完成") { model.dialog = nil }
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
            return "下載項目"
        }
        return roots.map { fileName($0) }.joined(separator: "、")
    }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.title = "選擇掃描資料夾"
        panel.prompt = "掃描"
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
                if !newRecords.isEmpty {
                    history.insert(contentsOf: newRecords, at: 0)
                    saveHistory()
                }
                if successes.count != newRecords.count {
                    note = "有項目缺少還原紀錄，請在 Finder 的垃圾桶中確認。"
                }
                dialog = .results("清理結果", results)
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
                dialog = .results("還原結果", results)
            } catch {
                note = error.localizedDescription
            }
        }
    }

    var historyURL: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("MacFileCleaner", isDirectory: true)
            .appendingPathComponent("trash-receipts.json")
    }

    func loadHistory() {
        do {
            history = try JSONDecoder().decode([TrashRecord].self, from: Data(contentsOf: historyURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        } catch {
            note = "讀取操作紀錄失敗。請在 Finder 的垃圾桶中確認。"
        }
        let existing = Set(history.map(\.receipt))
        let recovered = Set(engine.backupReceipts()).subtracting(existing)
        if !recovered.isEmpty {
            let now = Date()
            history.insert(contentsOf: recovered.sorted { $0.original < $1.original }
                .map { TrashRecord(receipt: $0, movedAt: now) }, at: 0)
            saveHistory()
        }
    }

    func saveHistory() {
        do {
            try FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(history).write(to: historyURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: historyURL.path)
        } catch {
            note = "操作紀錄無法寫入。這次開啟 App 期間仍可在操作紀錄中還原。"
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

private struct TrashRecord: Codable, Identifiable {
    var id = UUID()
    let receipt: Receipt
    let movedAt: Date
    var restoredAt: Date?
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
        case .scan: "掃描中"
        case .move: "移到垃圾桶中"
        case .restore: "還原中"
        }
    }
}

private enum FileCategory: String, CaseIterable, Identifiable {
    case all, duplicate, large, installer, archive, ai, protected, history, line
    var id: String { rawValue }
    static let auditCases = allCases.filter { $0 != .history && $0 != .line }

    var title: String {
        switch self {
        case .all: "全部項目"
        case .duplicate: "重複檔案"
        case .large: "大型檔案"
        case .installer: "舊安裝檔"
        case .archive: "壓縮檔"
        case .ai: "AI 與自動化產物"
        case .protected: "受保護項目"
        case .history: "操作紀錄"
        case .line: "LINE"
        }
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
        case .size: "檔案由大到小"
        case .date: "最近修改優先"
        case .name: "依檔名排序"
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
        case .all: "所有大小"
        case .oneMB: "至少 1 MB"
        case .hundredMB: "至少 100 MB"
        case .oneGB: "至少 1 GB"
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
        case .all: "所有修改日期"
        case .lastWeek: "最近 7 天"
        case .older: "至少 90 天前"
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

private func statusTitle(_ value: String) -> String {
    switch value {
    case "moved": "已移到垃圾桶"
    case "restored": "已還原"
    case "skipped": "已略過"
    default: "失敗"
    }
}

private func statusIcon(_ value: String) -> String {
    switch value {
    case "moved", "restored": "checkmark.circle.fill"
    case "skipped": "minus.circle"
    default: "exclamationmark.circle"
    }
}
