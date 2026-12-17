import AppKit
import Combine
import SwiftUI

// LINE optimisation pane: read-only health check, normal-quit restart, folder sizes.
// Obliterator never touches files inside LINE's folders.

@MainActor
final class LineModel: ObservableObject {
    struct Health {
        var line: LineSample?
        var machine: MachineSample
        var takenAt: Date
        var advice: RestartAdvice?
    }

    @Published var health: Health?
    @Published var isSampling = false
    @Published var capacity: FolderSizeReport?
    @Published var isCalculating = false
    @Published var restartResult: LineRestartResult?
    @Published var showRestartConfirm = false
    @Published var lineAppURL: URL?
    @Published var memory: MemoryReport?
    @Published var quitResult: AppQuitResult?
    @Published var quitTarget: MemoryGroup?
    @Published var showQuitConfirm = false

    private let coordinator = ActionCoordinator()
    private var coordinatorObservation: AnyCancellable?

    init() {
        coordinatorObservation = coordinator.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    var isRestarting: Bool { coordinator.activity == .restartingLine }
    var isBusy: Bool { coordinator.activity != nil }
    var activity: ActionCoordinator.Activity? { coordinator.activity }

    // Increasing request ids: an older request finishing late must not overwrite a newer one.
    private var healthRequest = 0
    private var capacityRequest = 0
    private var capacityWork: Task<FolderSizeReport?, Never>?

    func refresh() {
        healthRequest += 1
        let request = healthRequest
        isSampling = true
        lineAppURL = LineApp.installedURL()
        Task {
            // Fresh lookup each time: LINE's pid changes after a restart.
            let line = await LineSampler.sample()
            let machine = await Task.detached { MachineSample.current() }.value
            let apps = MemoryUsage.regularApps()
            let usage = await Task.detached { MemoryUsage.sample(apps: apps) }.value
            guard request == healthRequest else { return }
            var advice: RestartAdvice?
            if let line {
                advice = LineAdvisor.advice(uptime: line.uptime, footprint: line.footprintBytes,
                                            compressed: line.compressedBytes, pressureLevel: machine.pressureLevel,
                                            groups: usage.adviceGroups)
            }
            restartResult = restartResult?.updated(with: line)
            memory = usage
            health = Health(line: line, machine: machine, takenAt: Date(), advice: advice)
            isSampling = false
        }
    }

    func recalculateCapacity() {
        capacityWork?.cancel()
        capacityRequest += 1
        let request = capacityRequest
        isCalculating = true
        // The detached task is the one running the scan, so cancelling it stops the scan itself.
        let work = Task.detached { LineFolders.scanHome() }
        capacityWork = work
        Task {
            let report = await work.value
            guard request == capacityRequest, let report else { return }
            capacity = report
            isCalculating = false
        }
    }

    func restart() {
        guard !isBusy else { return }
        restartResult = nil
        Task {
            if let result = await coordinator.restartLine(using: SystemLineControl()) {
                restartResult = result
                refresh()
            }
        }
    }

    func requestQuit(_ group: MemoryGroup) {
        guard !isBusy else { return }
        quitTarget = group
        showQuitConfirm = true
    }

    func confirmQuit() {
        guard !isBusy, let target = quitTarget else { return }
        quitResult = nil
        Task {
            if let result = await coordinator.quitApp(target, using: SystemAppQuitControl()) {
                quitResult = result
                refresh()
            }
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func openLine() {
        guard !isRestarting, let url = lineAppURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

struct LineView: View {
    @ObservedObject var model: LineModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                healthSection
                restartSection
                memorySection
                cacheGuideSection
                capacitySection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .task {
            if model.health == nil && !model.isSampling { model.refresh() }
            if model.capacity == nil && !model.isCalculating { model.recalculateCapacity() }
        }
        .alert("Restart LINE?", isPresented: $model.showRestartConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Restart") { model.restart() }
        } message: {
            Text("Do not restart during a call or file transfer. LINE quits normally (same as ⌘Q), never by force. If LINE is waiting for your response, the restart stops.")
        }
        .alert("Quit this app?", isPresented: $model.showQuitConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Quit") { model.confirmQuit() }
        } message: {
            Text(verbatim: model.quitTarget.map(quitConfirmMessage) ?? "")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: "LINE").font(.title.bold())
            Spacer()
            if model.isSampling { ProgressView().controlSize(.small) }
            Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                .disabled(model.isBusy)
                .accessibilityIdentifier("line-refresh")
        }
    }

    // MARK: health

    @ViewBuilder private var healthSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Health Check (read-only)").font(.headline)
            if let health = model.health {
                if let line = health.line {
                    infoRow("LINE uptime", formatUptime(line.uptime))
                    infoRow("LINE memory", line.footprintBytes.map(formatMemory) ?? unavailable)
                    infoRow("LINE compressed memory", line.compressedBytes.map(formatMemory) ?? unavailable)
                } else {
                    Label("LINE is not running", systemImage: "moon.zzz").font(.callout.weight(.medium))
                    if model.lineAppURL != nil {
                        Button("Open LINE") { model.openLine() }
                            .disabled(model.isRestarting)
                    }
                }
                infoRow("Physical memory", health.machine.physicalMemory.map { formatMemory(Int64(clamping: $0)) } ?? unavailable)
                infoRow("Swap used", health.machine.swapUsed.map { formatMemory(Int64(clamping: $0)) } ?? unavailable)
                infoRow("Memory pressure", health.machine.pressureLevel.map(LineAdvisor.pressureName) ?? unavailable)
                infoRow("Home disk free", health.machine.diskAvailable.map(formatBytes) ?? unavailable)
                Text("Sampled at \(health.takenAt.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
                if let advice = health.advice {
                    adviceView(advice, compressedUnreadable: health.line?.compressedBytes == nil)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Sampling").foregroundStyle(.secondary)
                }
            }
        }
        .sectionStyle()
    }

    private func adviceView(_ advice: RestartAdvice, compressedUnreadable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if advice.recommended {
                Label("Restarting LINE is recommended", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                ForEach(advice.reasons, id: \.self) { Text(verbatim: "• \($0)").font(.callout) }
            }
            if !advice.limitedHelp.isEmpty {
                Label("Memory pressure is high, but restarting LINE will help little", systemImage: "info.circle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                ForEach(advice.limitedHelp) { group in
                    Text(verbatim: "• \(group.name): \(formatMemory(group.bytes))").font(.callout)
                }
                Text("These use more memory than LINE. Apps with a Quit button can be quit from the memory list below; background processes have no Quit button.")
                    .font(.callout)
            } else if !advice.recommended {
                Label("Below the restart-recommendation thresholds", systemImage: "checkmark.circle").font(.callout)
            }
            if compressedUnreadable {
                Text("Compressed memory could not be read, so only memory pressure was used.").font(.caption).foregroundStyle(.secondary)
            }
            Text("Thresholds come from an unverified hypothesis in the research report. It is not confirmed that restarting reduces lag.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: restart

    private var restartSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Restart LINE").font(.headline)
            Text("LINE quits normally (same as ⌘Q), never by force. Do not restart during a call or file transfer.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Restart LINE", systemImage: "arrow.triangle.2.circlepath") {
                    model.showRestartConfirm = true
                }
                .disabled(model.isBusy || model.health?.line == nil)
                .accessibilityIdentifier("line-restart")
                if model.isRestarting {
                    ProgressView().controlSize(.small)
                    Text("Restarting, waiting up to 20 seconds…").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let result = model.restartResult { restartResultView(result) }
        }
        .sectionStyle()
    }

    @ViewBuilder private func restartResultView(_ result: LineRestartResult) -> some View {
        switch result {
        case .notRunning:
            Text("LINE is not running.").font(.callout)
        case .appNotFound:
            Text("Could not find LINE's app location, so LINE was not quit.").font(.callout)
        case .notTerminated:
            Label("LINE did not quit. It may be waiting for your response (for example a confirmation box). Switch to LINE to check.", systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.orange)
        case .openFailed:
            Label("LINE quit, but reopening failed. Please open LINE manually.", systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.orange)
        case .notReady:
            Label("LINE has not finished starting. Press Refresh in a moment.", systemImage: "hourglass")
                .font(.callout).foregroundStyle(.orange)
        case .restarted(let before, let after):
            VStack(alignment: .leading, spacing: 6) {
                Label("LINE restarted", systemImage: "checkmark.circle.fill").font(.callout.weight(.medium))
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Text("Before restart").font(.caption).foregroundStyle(.secondary)
                        Text("After restart").font(.caption).foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Memory")
                        Text(before.footprintBytes.map(formatMemory) ?? unavailable)
                        Text(after.footprintBytes.map(formatMemory) ?? unavailable)
                    }
                    GridRow {
                        Text("Compressed")
                        Text(before.compressedBytes.map(formatMemory) ?? unavailable)
                        Text(after.compressedBytes.map(formatMemory) ?? unavailable)
                    }
                }
                .font(.callout.monospacedDigit())
            }
        }
    }

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Apps Using the Most Memory (read-only list)").font(.headline)
            if case .quitting(let pid) = model.activity, let name = model.quitTarget?.name, model.quitTarget?.pid == pid {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Quitting \(name), waiting up to 10 seconds…").font(.callout).foregroundStyle(.secondary)
                }
            }
            Text("Memory is each app's physical footprint, summed over the app's own processes. Quit works like ⌘Q and never forces an app to quit.")
                .font(.callout).foregroundStyle(.secondary)
            if let report = model.memory {
                if report.listUnavailable {
                    Text("Could not read the process list.").font(.callout)
                } else {
                    ForEach(report.shown) { memoryRow($0) }
                    if let rest = report.rest {
                        Text("Other \(rest.count) groups, \(formatMemory(rest.bytes)) in total")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    let unreadable = report.unreadableCount
                    Text("\(unreadable) processes could not be read (other users or the system) and are not counted.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let result = model.quitResult { quitResultView(result) }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Sampling").foregroundStyle(.secondary)
                }
            }
        }
        .sectionStyle()
    }

    private func memoryRow(_ group: MemoryGroup) -> some View {
        let count = group.processCount
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: group.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    if group.isBackground {
                        Text("Background process").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Processes: \(count)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(formatMemory(group.bytes)).font(.callout.monospacedDigit())
            quitControl(for: group).frame(width: 150, alignment: .trailing)
        }
    }

    @ViewBuilder private func quitControl(for group: MemoryGroup) -> some View {
        switch group.quitEligibility(ownPid: ProcessInfo.processInfo.processIdentifier,
                                     ownBundleIdentifier: Bundle.main.bundleIdentifier) {
        case .allowed:
            Button("Quit") { model.requestQuit(group) }
                .disabled(model.isBusy)
                .accessibilityIdentifier("memory-quit-\(group.pid)")
        case .useLineRestart:
            Text("Use Restart LINE above").font(.caption).foregroundStyle(.secondary)
        case .unavailable:
            EmptyView()
        }
    }

    private func quitConfirmMessage(_ target: MemoryGroup) -> String {
        let name = target.name
        return String(localized: "Quit \(name), which is using \(formatMemory(target.bytes))? This is the same as ⌘Q. If the app has unsaved work it asks you itself, and Obliterator never forces it to quit.")
    }

    @ViewBuilder private func quitResultView(_ result: AppQuitResult) -> some View {
        switch result {
        case .identityChanged(let name):
            Label(String(localized: "\(name) has already quit or was replaced by another process. Nothing was sent."),
                  systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.orange)
        case .refused(let name):
            Label(String(localized: "\(name) declined to quit."), systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.orange)
        case .stillRunning(let name):
            Label(String(localized: "\(name) is still running. It may be asking whether to save; check its window."),
                  systemImage: "hourglass")
                .font(.callout).foregroundStyle(.orange)
        case .quit(let name, let beforeBytes, let before, let after):
            VStack(alignment: .leading, spacing: 6) {
                Label(String(localized: "\(name) quit (it was using \(formatMemory(beforeBytes)))"),
                      systemImage: "checkmark.circle.fill").font(.callout.weight(.medium))
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Text("Before quit").font(.caption).foregroundStyle(.secondary)
                        Text("After quit").font(.caption).foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Swap used")
                        Text(before.swapUsed.map { formatMemory(Int64(clamping: $0)) } ?? unavailable)
                        Text(after.swapUsed.map { formatMemory(Int64(clamping: $0)) } ?? unavailable)
                    }
                    GridRow {
                        Text("Memory pressure")
                        Text(before.pressureLevel.map(LineAdvisor.pressureName) ?? unavailable)
                        Text(after.pressureLevel.map(LineAdvisor.pressureName) ?? unavailable)
                    }
                }
                .font(.callout.monospacedDigit())
            }
        }
    }

    // MARK: cache guide

    private var cacheGuideSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Clear the LINE cache (do it inside LINE)").font(.headline)
            Text("Obliterator never touches LINE's files. The steps below are instructions only.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("1. First save any photos, videos and files you still need and can still open.").font(.callout)
                Text("LINE's official guide: “You will not be able to view data such as photos or videos after their storage period has passed.”")
                    .font(.callout).foregroundStyle(.secondary)
                Link(destination: URL(string: "https://help.line.me/line/?contentId=20005079&lang=en")!) {
                    Text(verbatim: "https://help.line.me/line/?contentId=20005079&lang=en")
                }
                    .font(.callout)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("2. In LINE open Settings → Data → Cache Data → Delete.").font(.callout)
                Text("This is the official PC/Mac path. Button names follow what your LINE shows. LINE says clearing the cache does not delete chat history.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Label("Do not press Chat History → Delete on the same page. LINE says deleting it cannot be undone.", systemImage: "exclamationmark.octagon.fill")
                .font(.callout.weight(.bold))
                .foregroundStyle(.red)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        }
        .sectionStyle()
    }

    // MARK: capacity

    private var capacitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LINE Folder Sizes (read-only)").font(.headline)
                Spacer()
                if model.isCalculating { ProgressView().controlSize(.small) }
                Button("Recalculate", systemImage: "arrow.clockwise") { model.recalculateCapacity() }
                    .accessibilityIdentifier("line-recalculate")
            }
            if let report = model.capacity {
                if report.rows.isEmpty && report.listingFailures.isEmpty {
                    Text("No LINE folders found.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(report.rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(row.path)
                        Text(statusText(row.status)).font(.callout.monospacedDigit())
                    }
                }
                if !report.rows.isEmpty || !report.listingFailures.isEmpty {
                    Divider()
                    HStack {
                        Text("Total").font(.callout.weight(.semibold))
                        Spacer()
                        Text(report.totalText(format: formatBytes))
                            .font(.callout.monospacedDigit().weight(.semibold))
                    }
                }
                ForEach(report.listingFailures, id: \.path) { failure in
                    Label(failure.permissionDenied
                          ? String(localized: "Cannot list \(failure.path) (no permission). LINE folders inside may be missing (incomplete).")
                          : String(localized: "Cannot list \(failure.path). LINE folders inside may be missing (incomplete)."),
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
                if report.needsFullDiskAccess { permissionNote }
            } else if model.isCalculating {
                Text("Calculating").foregroundStyle(.secondary)
            }
        }
        .sectionStyle()
    }

    private var permissionNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Some folders cannot be read, so their size is unknown. To calculate sizes, allow Obliterator under Full Disk Access in System Settings. Reopen Obliterator after granting it; after Obliterator is repackaged you may need to grant it again (ad-hoc signature, unverified).")
                .font(.callout).foregroundStyle(.secondary)
            Button("Open Full Disk Access Settings") { model.openFullDiskAccessSettings() }
        }
    }

    private func statusText(_ status: FolderSizeStatus) -> String {
        switch status {
        case .complete(let bytes): formatBytes(bytes)
        case .incomplete(let atLeast, let unreadable, _):
            String(localized: "At least \(formatBytes(atLeast)) (incomplete, \(unreadable) unreadable)")
        case .denied: String(localized: "No permission; size unknown")
        case .unreadable: String(localized: "Unreadable; size unknown")
        }
    }

    // MARK: helpers

    private var unavailable: String { String(localized: "Unavailable") }

    private func infoRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }

    // Memory figures use binary units like `top`; file sizes match the rest of the app.
    private func formatMemory(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .memory)
    }

    private func formatBytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private func formatUptime(_ seconds: TimeInterval) -> String {
        let hours = Int(seconds / 3600)
        if hours >= 24 {
            let days = hours / 24
            let rest = hours % 24
            return String(localized: "\(days) d \(rest) h")
        }
        let minutes = Int(seconds / 60) % 60
        return String(localized: "\(hours) h \(minutes) min")
    }
}

private extension View {
    func sectionStyle() -> some View {
        self
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}
