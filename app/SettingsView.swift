import AppKit
import SwiftUI

@MainActor
final class UpdateModel: ObservableObject {
    @Published private(set) var notice: UpdateNotice?
    @Published var enabled: Bool
    private let checker: UpdateChecker
    private let store: UserDefaults
    private var loop: Task<Void, Never>?

    init(store: UserDefaults = .standard, currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) {
        self.store = store
        checker = UpdateChecker.live(store: store, currentVersion: currentVersion)
        enabled = UpdateChecker.isEnabled(store)
        notice = checker.notice()
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.checker.checkIfDue()
                self.refresh()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    func refresh() {
        enabled = UpdateChecker.isEnabled(store)
        notice = checker.notice()
    }

    func setEnabled(_ value: Bool) {
        store.set(value, forKey: UpdateChecker.enabledKey)
        refresh()
    }

    func skip() {
        guard let notice else { return }
        checker.skip(notice)
        refresh()
    }

    func download() {
        guard let notice else { return }
        NSWorkspace.shared.open(notice.url)
    }
}

struct UpdateBanner: View {
    @ObservedObject var updates: UpdateModel

    var body: some View {
        if let notice = updates.notice {
            let name = notice.version
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                Text("A new version of Obliterator is available: \(name)")
                    .accessibilityIdentifier("update-banner")
                Spacer(minLength: 10)
                Button("Download") { updates.download() }
                    .accessibilityIdentifier("update-download")
                Button("Skip This Version") { updates.skip() }
                    .accessibilityIdentifier("update-skip")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var updates: UpdateModel

    var body: some View {
        let name = versionName
        Form {
            Toggle("Check for updates automatically", isOn: Binding(
                get: { updates.enabled },
                set: { updates.setEnabled($0) }
            ))
            Text("At most once a day, Obliterator asks GitHub for the latest release. No personal data is sent.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("Version \(name)")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .scrollIndicators(.never)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var versionName: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
