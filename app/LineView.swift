import AppKit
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
    @Published var isRestarting = false
    @Published var restartResult: LineRestartResult?
    @Published var showRestartConfirm = false
    @Published var lineAppURL: URL?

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
            guard request == healthRequest else { return }
            var advice: RestartAdvice?
            if let line {
                advice = LineAdvisor.advice(uptime: line.uptime, footprint: line.footprintBytes,
                                            compressed: line.compressedBytes, pressureLevel: machine.pressureLevel)
            }
            restartResult = restartResult?.updated(with: line)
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
        guard !isRestarting else { return }
        isRestarting = true
        restartResult = nil
        Task {
            let result = await LineRestarter.restart(using: SystemLineControl())
            restartResult = result
            isRestarting = false
            refresh()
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
        .alert("重新啟動 LINE？", isPresented: $model.showRestartConfirm) {
            Button("取消", role: .cancel) {}
            Button("重新啟動") { model.restart() }
        } message: {
            Text("通話或傳送檔案中請勿重新啟動。LINE 會正常結束（等同 ⌘Q），不會強制結束；如果 LINE 正在等你回應，會停止重開。")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("LINE").font(.title.bold())
            Spacer()
            if model.isSampling { ProgressView().controlSize(.small) }
            Button("重新整理", systemImage: "arrow.clockwise") { model.refresh() }
                .disabled(model.isRestarting)
                .accessibilityIdentifier("line-refresh")
        }
    }

    // MARK: health

    @ViewBuilder private var healthSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("健檢（唯讀）").font(.headline)
            if let health = model.health {
                if let line = health.line {
                    infoRow("LINE 執行時間", formatUptime(line.uptime))
                    infoRow("LINE 記憶體", line.footprintBytes.map(formatMemory) ?? "無法讀取")
                    infoRow("LINE 壓縮量", line.compressedBytes.map(formatMemory) ?? "無法讀取")
                } else {
                    Label("LINE 未執行", systemImage: "moon.zzz").font(.callout.weight(.medium))
                    if model.lineAppURL != nil {
                        Button("開啟 LINE") { model.openLine() }
                            .disabled(model.isRestarting)
                    }
                }
                infoRow("實體記憶體", health.machine.physicalMemory.map { formatMemory(Int64(clamping: $0)) } ?? "無法讀取")
                infoRow("Swap 已用", health.machine.swapUsed.map { formatMemory(Int64(clamping: $0)) } ?? "無法讀取")
                infoRow("記憶體壓力", health.machine.pressureLevel.map(LineAdvisor.pressureName) ?? "無法讀取")
                infoRow("家目錄磁碟剩餘", health.machine.diskAvailable.map(formatBytes) ?? "無法讀取")
                Text("取樣時間 \(health.takenAt.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
                if let advice = health.advice {
                    adviceView(advice, compressedUnreadable: health.line?.compressedBytes == nil)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("取樣中").foregroundStyle(.secondary)
                }
            }
        }
        .sectionStyle()
    }

    private func adviceView(_ advice: RestartAdvice, compressedUnreadable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if advice.recommended {
                Label("建議重新啟動 LINE", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                ForEach(advice.reasons, id: \.self) { Text("• \($0)").font(.callout) }
            } else {
                Label("目前未達建議重開的門檻", systemImage: "checkmark.circle").font(.callout)
            }
            if compressedUnreadable {
                Text("壓縮量無法讀取，只用記憶體壓力判斷。").font(.caption).foregroundStyle(.secondary)
            }
            Text("門檻依據：研究報告的待驗證假說，尚未證實重開能改善卡頓。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: restart

    private var restartSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("重新啟動 LINE").font(.headline)
            Text("LINE 會正常結束（等同 ⌘Q），不會強制結束。通話或傳送檔案中請勿重新啟動。")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("重新啟動 LINE", systemImage: "arrow.triangle.2.circlepath") {
                    model.showRestartConfirm = true
                }
                .disabled(model.isRestarting || model.health?.line == nil)
                .accessibilityIdentifier("line-restart")
                if model.isRestarting {
                    ProgressView().controlSize(.small)
                    Text("重新啟動中，最多等待 20 秒…").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let result = model.restartResult { restartResultView(result) }
        }
        .sectionStyle()
    }

    @ViewBuilder private func restartResultView(_ result: LineRestartResult) -> some View {
        switch result {
        case .notRunning:
            Text("LINE 未執行。").font(.callout)
        case .appNotFound:
            Text("找不到 LINE 的 App 位置，沒有結束 LINE。").font(.callout)
        case .notTerminated:
            Label("LINE 沒有結束，可能正在等你回應（例如確認框）。請切到 LINE 查看。", systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.orange)
        case .openFailed:
            Label("LINE 已結束，但重新開啟失敗。請手動開啟 LINE。", systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.orange)
        case .notReady:
            Label("LINE 尚未啟動完成，請稍後按重新整理", systemImage: "hourglass")
                .font(.callout).foregroundStyle(.orange)
        case .restarted(let before, let after):
            VStack(alignment: .leading, spacing: 6) {
                Label("已重新啟動 LINE", systemImage: "checkmark.circle.fill").font(.callout.weight(.medium))
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                    GridRow {
                        Text("").frame(width: 1)
                        Text("重開前").font(.caption).foregroundStyle(.secondary)
                        Text("重開後").font(.caption).foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("記憶體")
                        Text(before.footprintBytes.map(formatMemory) ?? "無法讀取")
                        Text(after.footprintBytes.map(formatMemory) ?? "無法讀取")
                    }
                    GridRow {
                        Text("壓縮量")
                        Text(before.compressedBytes.map(formatMemory) ?? "無法讀取")
                        Text(after.compressedBytes.map(formatMemory) ?? "無法讀取")
                    }
                }
                .font(.callout.monospacedDigit())
            }
        }
    }

    // MARK: cache guide

    private var cacheGuideSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("清除 LINE 快取（請在 LINE 內操作）").font(.headline)
            Text("Obliterator 不會動 LINE 的任何檔案，以下只是操作說明。")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("1. 先另存仍打得開、需要保留的照片、影片、檔案。").font(.callout)
                Text("LINE 官方說明：「You will not be able to view data such as photos or videos after their storage period has passed.」")
                    .font(.callout).foregroundStyle(.secondary)
                Link("https://help.line.me/line/?contentId=20005079&lang=en",
                     destination: URL(string: "https://help.line.me/line/?contentId=20005079&lang=en")!)
                    .font(.callout)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("2. 在 LINE 開啟「設定 → 資料 → 快取資料 → 刪除」。").font(.callout)
                Text("這是官方 PC／Mac 路徑；實際按鈕名稱以你的 LINE 畫面為準。官方說明：清快取不會刪除聊天記錄。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Label("不要按同一頁的「聊天記錄 → 刪除」。官方說明刪除後無法復原。", systemImage: "exclamationmark.octagon.fill")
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
                Text("LINE 資料夾容量（唯讀）").font(.headline)
                Spacer()
                if model.isCalculating { ProgressView().controlSize(.small) }
                Button("重新計算", systemImage: "arrow.clockwise") { model.recalculateCapacity() }
                    .accessibilityIdentifier("line-recalculate")
            }
            if let report = model.capacity {
                if report.rows.isEmpty && report.listingFailures.isEmpty {
                    Text("找不到 LINE 的資料夾。").font(.callout).foregroundStyle(.secondary)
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
                        Text("合計").font(.callout.weight(.semibold))
                        Spacer()
                        Text(report.totalText(format: formatBytes))
                            .font(.callout.monospacedDigit().weight(.semibold))
                    }
                }
                ForEach(report.listingFailures, id: \.path) { failure in
                    Label("無法列出 \(failure.path)\(failure.permissionDenied ? "（無權限）" : "")，可能漏掉其中的 LINE 資料夾（不完整）",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
                if report.needsFullDiskAccess { permissionNote }
            } else if model.isCalculating {
                Text("計算中").foregroundStyle(.secondary)
            }
        }
        .sectionStyle()
    }

    private var permissionNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("有資料夾沒有讀取權限，所以大小未知。要計算容量，需要在系統設定的「完全取用磁碟」允許 Obliterator。授權後要重開 Obliterator；重新打包 Obliterator 後可能要重新授權（ad-hoc 簽章，未驗證）。")
                .font(.callout).foregroundStyle(.secondary)
            Button("開啟完全取用磁碟設定") { model.openFullDiskAccessSettings() }
        }
    }

    private func statusText(_ status: FolderSizeStatus) -> String {
        switch status {
        case .complete(let bytes): formatBytes(bytes)
        case .incomplete(let atLeast, let unreadable, _): "至少 \(formatBytes(atLeast))（不完整，\(unreadable) 個項目無法讀取）"
        case .denied: "無權限，大小未知"
        case .unreadable: "無法讀取，大小未知"
        }
    }

    // MARK: helpers

    private func infoRow(_ label: String, _ value: String) -> some View {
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
        return hours >= 24 ? "\(hours / 24) 天 \(hours % 24) 小時" : "\(hours) 小時 \(Int(seconds / 60) % 60) 分"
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
