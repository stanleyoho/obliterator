import AppKit
import Combine
import Darwin
import Foundation

enum MemoryLimits {
    static let shownGroupCount = 8
    static let parentChainLimit = 64
    static let quitTimeout: Double = 10
    static let quitPollInterval: Double = 0.5
    static let finderBundleIdentifier = "com.apple.finder"
}

struct RegularApp: Equatable, Sendable {
    var pid: Int32
    var name: String
    var bundleIdentifier: String?
    var bundlePath: String?
    var launchDate: Date?
}

struct MemoryGroup: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var bytes: Int64
    var processCount: Int
    var pid: Int32
    var isBackground: Bool
    var bundleIdentifier: String?
    var launchDate: Date?

    static func precedes(_ lhs: MemoryGroup, _ rhs: MemoryGroup) -> Bool {
        if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
        let order = lhs.name.localizedStandardCompare(rhs.name)
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.pid < rhs.pid
    }

    var isLine: Bool {
        !isBackground && bundleIdentifier == LineThresholds.bundleIdentifier
    }
}

enum QuitEligibility: Equatable, Sendable {
    case allowed
    case unavailable
    case useLineRestart
}

extension MemoryGroup {
    func quitEligibility(ownPid: Int32, ownBundleIdentifier: String?) -> QuitEligibility {
        if isBackground { return .unavailable }
        if pid == ownPid { return .unavailable }
        if let ownBundleIdentifier, bundleIdentifier == ownBundleIdentifier { return .unavailable }
        if bundleIdentifier == MemoryLimits.finderBundleIdentifier { return .unavailable }
        if isLine { return .useLineRestart }
        return .allowed
    }
}

struct MemoryRest: Equatable, Sendable {
    var count: Int
    var bytes: Int64
}

struct MemoryReport: Equatable, Sendable {
    var groups: [MemoryGroup]
    var unreadableCount: Int
    var listUnavailable: Bool

    var shown: [MemoryGroup] {
        Array(groups.prefix(MemoryLimits.shownGroupCount))
    }

    var rest: MemoryRest? {
        let others = groups.dropFirst(MemoryLimits.shownGroupCount)
        guard !others.isEmpty else { return nil }
        return MemoryRest(count: others.count, bytes: MemoryUsage.saturatingTotal(others.map(\.bytes)))
    }

    var adviceGroups: [MemoryGroup]? {
        listUnavailable ? nil : groups
    }
}

enum FootprintRead: Equatable, Sendable {
    case bytes(Int64)
    case exited
    case denied
}

protocol ProcessProbe: Sendable {
    func listPids() -> [Int32]?
    func footprint(pid: Int32) -> FootprintRead
    func parentPid(pid: Int32) -> Int32?
    func executablePath(pid: Int32) -> String?
    func processName(pid: Int32) -> String?
}

enum MemoryUsage {
    static func saturatingTotal(_ values: [Int64]) -> Int64 {
        var total: Int64 = 0
        for value in values {
            let (sum, overflow) = total.addingReportingOverflow(value)
            if overflow { return Int64.max }
            total = sum
        }
        return total
    }

    static func report(probe: ProcessProbe, apps: [RegularApp]) -> MemoryReport {
        guard let pids = probe.listPids(), !pids.isEmpty else {
            return MemoryReport(groups: [], unreadableCount: 0, listUnavailable: true)
        }
        var appByPid: [Int32: RegularApp] = [:]
        for app in apps { appByPid[app.pid] = app }
        let bundles = apps.compactMap { app -> (prefix: String, app: RegularApp)? in
            guard var path = app.bundlePath, !path.isEmpty else { return nil }
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            return (path + "/", app)
        }
        .sorted { lhs, rhs in
            lhs.prefix.count != rhs.prefix.count ? lhs.prefix.count > rhs.prefix.count : lhs.app.pid < rhs.app.pid
        }

        var order: [String] = []
        var groups: [String: MemoryGroup] = [:]
        var amounts: [String: [Int64]] = [:]
        var unreadable = 0
        var seen = Set<Int32>()

        for pid in pids where seen.insert(pid).inserted {
            let bytes: Int64
            switch probe.footprint(pid: pid) {
            case .exited: continue
            case .denied:
                unreadable += 1
                continue
            case .bytes(let value): bytes = value
            }
            let path = probe.executablePath(pid: pid)
            var entry: MemoryGroup
            if let app = owner(of: pid, path: path, appByPid: appByPid, bundles: bundles, probe: probe) {
                entry = MemoryGroup(id: "app:\(app.pid)", name: app.name, bytes: 0, processCount: 0, pid: app.pid,
                                    isBackground: false, bundleIdentifier: app.bundleIdentifier,
                                    launchDate: app.launchDate)
            } else if let name = backgroundName(pid: pid, path: path, probe: probe) {
                entry = MemoryGroup(id: "bg:\(name)", name: name, bytes: 0, processCount: 0, pid: pid,
                                    isBackground: true, bundleIdentifier: nil, launchDate: nil)
            } else {
                unreadable += 1
                continue
            }
            if var existing = groups[entry.id] {
                existing.processCount += 1
                existing.pid = min(existing.pid, entry.pid)
                groups[entry.id] = existing
            } else {
                entry.processCount = 1
                groups[entry.id] = entry
                order.append(entry.id)
            }
            amounts[entry.id, default: []].append(bytes)
        }

        var result: [MemoryGroup] = []
        for id in order {
            guard var group = groups[id] else { continue }
            group.bytes = saturatingTotal(amounts[id] ?? [])
            result.append(group)
        }
        result.sort(by: MemoryGroup.precedes)
        return MemoryReport(groups: result, unreadableCount: unreadable, listUnavailable: false)
    }

    private static func owner(of pid: Int32, path: String?, appByPid: [Int32: RegularApp],
                              bundles: [(prefix: String, app: RegularApp)], probe: ProcessProbe) -> RegularApp? {
        if let app = appByPid[pid] { return app }
        var visited: Set<Int32> = [pid]
        var current = pid
        for _ in 0..<MemoryLimits.parentChainLimit {
            guard let parent = probe.parentPid(pid: current), parent > 1, visited.insert(parent).inserted else { break }
            if let app = appByPid[parent] { return app }
            current = parent
        }
        if let path {
            for bundle in bundles where path.hasPrefix(bundle.prefix) { return bundle.app }
        }
        return nil
    }

    private static func backgroundName(pid: Int32, path: String?, probe: ProcessProbe) -> String? {
        if let path {
            let component = (path as NSString).lastPathComponent
            if !component.isEmpty { return component }
        }
        if let name = probe.processName(pid: pid), !name.isEmpty { return name }
        return nil
    }

    @MainActor static func regularApps() -> [RegularApp] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map { app in
                RegularApp(
                    pid: app.processIdentifier,
                    name: app.localizedName ?? app.bundleIdentifier ?? String(app.processIdentifier),
                    bundleIdentifier: app.bundleIdentifier,
                    bundlePath: app.bundleURL?.path,
                    launchDate: app.launchDate
                )
            }
    }

    static func sample(apps: [RegularApp]) -> MemoryReport {
        report(probe: SystemProcessProbe(), apps: apps)
    }
}

struct SystemProcessProbe: ProcessProbe {
    func listPids() -> [Int32]? {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return nil }
        var buffer = [Int32](repeating: 0, count: Int(estimate) * 2 + 128)
        let count = buffer.withUnsafeMutableBytes { raw in
            proc_listallpids(raw.baseAddress, Int32(raw.count))
        }
        guard count > 0 else { return nil }
        return Array(buffer.prefix(Int(count)))
    }

    func footprint(pid: Int32) -> FootprintRead {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        if result == 0 { return .bytes(Int64(clamping: info.ri_phys_footprint)) }
        return errno == ESRCH ? .exited : .denied
    }

    func parentPid(pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard result == size else { return nil }
        return Int32(clamping: info.pbi_ppid)
    }

    func executablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    func processName(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

enum AppQuitResult: Equatable, Sendable {
    case identityChanged(name: String)
    case refused(name: String)
    case stillRunning(name: String)
    case quit(name: String, beforeBytes: Int64, before: MachineSample, after: MachineSample)
}

protocol AppQuitControl: Sendable {
    func identity(pid: Int32) async -> LineIdentity?
    func requestTerminate(pid: Int32, expected: LineIdentity) async -> Bool
    func machine() async -> MachineSample
    func sleep(_ seconds: Double) async
}

enum AppQuitter {
    static func quit(_ target: MemoryGroup, using control: AppQuitControl) async -> AppQuitResult {
        let expected = LineIdentity(bundleIdentifier: target.bundleIdentifier, launchDate: target.launchDate)
        guard await control.identity(pid: target.pid) == expected else {
            return .identityChanged(name: target.name)
        }
        let before = await control.machine()
        guard await control.requestTerminate(pid: target.pid, expected: expected) else {
            return .refused(name: target.name)
        }
        var waited = 0.0
        var gone = await control.identity(pid: target.pid) != expected
        while !gone && waited < MemoryLimits.quitTimeout {
            await control.sleep(MemoryLimits.quitPollInterval)
            waited += MemoryLimits.quitPollInterval
            gone = await control.identity(pid: target.pid) != expected
        }
        guard gone else { return .stillRunning(name: target.name) }
        let after = await control.machine()
        return .quit(name: target.name, beforeBytes: target.bytes, before: before, after: after)
    }
}

struct SystemAppQuitControl: AppQuitControl {
    func identity(pid: Int32) async -> LineIdentity? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
        return LineIdentity(bundleIdentifier: app.bundleIdentifier, launchDate: app.launchDate)
    }

    func requestTerminate(pid: Int32, expected: LineIdentity) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              LineIdentity(bundleIdentifier: app.bundleIdentifier, launchDate: app.launchDate) == expected
        else { return false }
        return app.terminate()
    }

    func machine() async -> MachineSample {
        await Task.detached { MachineSample.current() }.value
    }

    func sleep(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}

@MainActor
final class ActionCoordinator: ObservableObject {
    enum Activity: Equatable, Sendable {
        case restartingLine
        case quitting(pid: Int32)
    }

    @Published private(set) var activity: Activity?

    func restartLine(using control: LineControl) async -> LineRestartResult? {
        guard activity == nil else { return nil }
        activity = .restartingLine
        defer { activity = nil }
        return await LineRestarter.restart(using: control)
    }

    func quitApp(_ target: MemoryGroup, using control: AppQuitControl) async -> AppQuitResult? {
        guard activity == nil else { return nil }
        activity = .quitting(pid: target.pid)
        defer { activity = nil }
        return await AppQuitter.quit(target, using: control)
    }
}
