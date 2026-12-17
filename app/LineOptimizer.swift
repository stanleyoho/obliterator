import AppKit
import Darwin
import Foundation

// Read-only LINE health check, restart helper and folder size calculation.
// Nothing here writes, moves or deletes files, and LINE is only ever asked to quit normally.

// MARK: - Thresholds

enum LineThresholds {
    static let bundleIdentifier = "jp.naver.line.mac"
    /// Restart advice: LINE has been running at least this long ...
    static let restartUptimeHours: Double = 72
    /// ... and compressed memory is at least this share of its footprint ...
    static let restartCompressionRatio: Double = 0.5
    /// ... or the system memory pressure level is at least this (1 normal, 2 warning, 4 critical).
    static let restartPressureLevel = 2
    static let terminateTimeout: Double = 20
    static let terminatePollInterval: Double = 0.5
    static let relaunchDelay: Double = 10
}

// MARK: - Samples

struct LineSample: Equatable, Sendable {
    var pid: Int32
    var uptime: TimeInterval
    /// `ri_phys_footprint`; nil when the kernel refused.
    var footprintBytes: Int64?
    /// CMPRS column of `top`; nil when it could not be read or parsed (never treated as 0).
    var compressedBytes: Int64?
    var bundleURL: URL?
    /// Together with the bundle id this identifies the process; a pid alone can be reused.
    var launchDate: Date?
}

/// Who a pid belongs to right now. Compared before every action on a pid.
struct LineIdentity: Equatable, Sendable {
    var bundleIdentifier: String?
    var launchDate: Date?
}

extension LineSample {
    var identity: LineIdentity {
        LineIdentity(bundleIdentifier: LineThresholds.bundleIdentifier, launchDate: launchDate)
    }
}

struct MachineSample: Equatable, Sendable {
    var physicalMemory: UInt64?
    var swapUsed: UInt64?
    /// 1 normal, 2 warning, 4 critical.
    var pressureLevel: Int?
    var diskAvailable: Int64?

    static func current() -> MachineSample {
        var memsize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        let memOK = sysctlbyname("hw.memsize", &memsize, &size, nil, 0) == 0

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapOK = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0

        var level: Int32 = 0
        var levelSize = MemoryLayout<Int32>.size
        let levelOK = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0) == 0

        let home = FileManager.default.homeDirectoryForCurrentUser
        let disk = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage

        return MachineSample(
            physicalMemory: memOK ? memsize : nil,
            swapUsed: swapOK ? swap.xsu_used : nil,
            pressureLevel: levelOK ? Int(level) : nil,
            diskAvailable: disk
        )
    }
}

// MARK: - top parsing

enum LineTopParser {
    /// Returns the CMPRS value in bytes for `pid` from `top -l 1 -pid <pid> -stats pid,mem,cmprs` output.
    /// nil for empty output, no data row after the header, a different pid, or an unparsable value.
    static func compressedBytes(from output: String, pid: Int32) -> Int64? {
        let lines = output.split(whereSeparator: \.isNewline).map { String($0) }
        guard let headerIndex = lines.lastIndex(where: { line in
            let columns = line.split(whereSeparator: \.isWhitespace)
            return columns.first == "PID" && columns.contains("CMPRS")
        }) else { return nil }
        let headers = lines[headerIndex].split(whereSeparator: \.isWhitespace).map(String.init)
        guard let pidColumn = headers.firstIndex(of: "PID"),
              let cmprsColumn = headers.firstIndex(of: "CMPRS") else { return nil }

        let rows = lines[(headerIndex + 1)...]
            .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .filter { $0.count > max(pidColumn, cmprsColumn) }
        // Use the last data row for this pid.
        guard let row = rows.last(where: { Int32($0[pidColumn]) == pid }) else { return nil }
        return parseSize(row[cmprsColumn])
    }

    /// Parses `1379M`, `0B`, `512K`, `2G`, `1.5G`, `12M+`, `3K-`. Units are powers of 1024.
    static func parseSize(_ text: String) -> Int64? {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.hasSuffix("+") || value.hasSuffix("-") { value.removeLast() }
        guard let unit = value.last else { return nil }
        var multiplier: Double = 1
        var number = value
        switch unit {
        case "B": number = String(value.dropLast())
        case "K": number = String(value.dropLast()); multiplier = 1024
        case "M": number = String(value.dropLast()); multiplier = 1024 * 1024
        case "G": number = String(value.dropLast()); multiplier = 1024 * 1024 * 1024
        case "T": number = String(value.dropLast()); multiplier = 1024 * 1024 * 1024 * 1024
        default: guard unit.isNumber else { return nil } // bare number means bytes
        }
        guard !number.isEmpty, let parsed = Double(number), parsed >= 0, parsed.isFinite else { return nil }
        return Int64(exactly: (parsed * multiplier).rounded())
    }
}

// MARK: - Restart advice

struct RestartAdvice: Equatable, Sendable {
    var recommended: Bool
    var reasons: [String]
    var limitedHelp: [MemoryGroup] = []
}

enum LineAdvisor {
    /// Recommend restart when (uptime >= 72h AND compressed/footprint >= 0.5) OR pressure >= 2.
    /// When compressed memory is unreadable, only the pressure condition applies.
    /// The thresholds come from an unverified hypothesis in docs/research/line-lag.md.
    static func advice(uptime: TimeInterval, footprint: Int64?, compressed: Int64?,
                       pressureLevel: Int?, groups: [MemoryGroup]? = nil) -> RestartAdvice {
        var reasons: [String] = []
        var limitedHelp: [MemoryGroup] = []
        if let compressed, let footprint, footprint > 0,
           uptime >= LineThresholds.restartUptimeHours * 3600 {
            let ratio = Double(compressed) / Double(footprint)
            if ratio >= LineThresholds.restartCompressionRatio {
                let hours = Int(uptime / 3600)
                let hoursLimit = Int(LineThresholds.restartUptimeHours)
                let ratioText = "\(Int((ratio * 100).rounded()))%"
                let ratioLimit = "\(Int(LineThresholds.restartCompressionRatio * 100))%"
                reasons.append(String(localized: "LINE has been running \(hours) h (threshold \(hoursLimit) h), compressed memory is \(ratioText) of its footprint (threshold \(ratioLimit))"))
            }
        }
        if let pressureLevel, pressureLevel >= LineThresholds.restartPressureLevel {
            let bigger = groupsBiggerThanLine(groups)
            if bigger.isEmpty {
                let pressure = pressureName(pressureLevel)
                reasons.append(String(localized: "System memory pressure is \(pressure) (threshold: Warning or above)"))
            } else {
                limitedHelp = Array(bigger.prefix(2))
            }
        }
        return RestartAdvice(recommended: !reasons.isEmpty, reasons: reasons, limitedHelp: limitedHelp)
    }

    static func groupsBiggerThanLine(_ groups: [MemoryGroup]?) -> [MemoryGroup] {
        guard let groups, let line = groups.filter(\.isLine).map(\.bytes).max() else { return [] }
        return groups.filter { !$0.isLine && $0.bytes > line }.sorted(by: MemoryGroup.precedes)
    }

    static func pressureName(_ level: Int) -> String {
        switch level {
        case 1: String(localized: "Normal")
        case 2: String(localized: "Warning")
        case 4: String(localized: "Critical")
        default: String(localized: "Unknown (\(level))")
        }
    }
}

// MARK: - Real sampling

enum LineSampler {
    /// Finds LINE again on every call (the pid changes after a restart). nil when LINE is not running.
    static func sample() async -> LineSample? {
        guard let app = NSRunningApplication
            .runningApplications(withBundleIdentifier: LineThresholds.bundleIdentifier)
            .first(where: { !$0.isTerminated }) else { return nil }
        let pid = app.processIdentifier
        let launch = app.launchDate
        let bundleURL = app.bundleURL
        let footprint = footprintBytes(pid: pid)
        let compressed = await topCompressedBytes(pid: pid)
        return LineSample(
            pid: pid,
            uptime: launch.map { Date().timeIntervalSince($0) } ?? 0,
            footprintBytes: footprint,
            compressedBytes: compressed,
            bundleURL: bundleURL,
            launchDate: launch
        )
    }

    static func footprintBytes(pid: Int32) -> Int64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { return nil }
        return Int64(clamping: info.ri_phys_footprint)
    }

    static func topCompressedBytes(pid: Int32) async -> Int64? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runTop(pid: pid))
            }
        }
    }

    private static func runTop(pid: Int32) -> Int64? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        process.arguments = ["-l", "1", "-pid", String(pid), "-stats", "pid,mem,cmprs"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Our own `top` helper process; stop it if it hangs.
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return LineTopParser.compressedBytes(from: text, pid: pid)
    }
}

// MARK: - Restart flow

protocol LineControl: Sendable {
    /// Fresh sample of the LINE that is running now; nil when not running.
    func sample() async -> LineSample?
    /// Identity of the live process with this pid; nil when no such process exists.
    func identity(pid: Int32) async -> LineIdentity?
    /// Normal quit request (same as ⌘Q). Must do nothing if the pid no longer has `expected` identity.
    func requestTerminate(pid: Int32, expected: LineIdentity) async -> Bool
    func openApp(at url: URL) async -> Bool
    func sleep(_ seconds: Double) async
}

enum LineRestartResult: Equatable, Sendable {
    case notRunning
    /// LINE's bundle location is unknown, so nothing was quit.
    case appNotFound(before: LineSample)
    /// LINE did not quit in time; it was not reopened and not force quit.
    case notTerminated(before: LineSample)
    case openFailed(before: LineSample)
    case restarted(before: LineSample, after: LineSample)
    /// No new LINE process after the wait (sample failed, or the pid did not change).
    case notReady(before: LineSample)

    /// A later sample of a new process (pid differs from before) completes a `notReady` result.
    func updated(with sample: LineSample?) -> LineRestartResult {
        if case .notReady(let before) = self, let sample, sample.pid != before.pid {
            return .restarted(before: before, after: sample)
        }
        return self
    }
}

enum LineRestarter {
    static func restart(using control: LineControl) async -> LineRestartResult {
        guard let before = await control.sample() else { return .notRunning }
        guard let bundleURL = before.bundleURL else { return .appNotFound(before: before) }

        // The pid may have been reused by another process: only the sampled identity counts as LINE.
        let expected = before.identity
        func stillLine() async -> Bool { await control.identity(pid: before.pid) == expected }

        if await stillLine() {
            _ = await control.requestTerminate(pid: before.pid, expected: expected)
        }
        var waited = 0.0
        var terminated = !(await stillLine())
        while !terminated && waited < LineThresholds.terminateTimeout {
            await control.sleep(LineThresholds.terminatePollInterval)
            waited += LineThresholds.terminatePollInterval
            terminated = !(await stillLine())
        }
        guard terminated else { return .notTerminated(before: before) }

        guard await control.openApp(at: bundleURL) else { return .openFailed(before: before) }
        await control.sleep(LineThresholds.relaunchDelay)
        guard let after = await control.sample(), after.pid != before.pid else {
            return .notReady(before: before)
        }
        return .restarted(before: before, after: after)
    }
}

struct SystemLineControl: LineControl {
    func sample() async -> LineSample? { await LineSampler.sample() }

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

    func openApp(at url: URL) async -> Bool {
        await Self.open(url)
    }

    @MainActor private static func open(_ url: URL) async -> Bool {
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        } catch {
            return false
        }
    }

    func sleep(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}

// MARK: - LINE app lookup

enum LineApp {
    /// URL of the installed LINE app, nil when it cannot be found.
    @MainActor static func installedURL() -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: LineThresholds.bundleIdentifier)
    }
}

// MARK: - Folder sizes (read-only)

enum FolderSizeStatus: Equatable, Sendable {
    /// Sum of logical file sizes; symbolic links are not followed.
    case complete(bytes: Int64)
    /// Some entries could not be read: at least `atLeast` bytes. `permissionDenied` of the
    /// `unreadable` entries failed with EPERM / EACCES.
    case incomplete(atLeast: Int64, unreadable: Int, permissionDenied: Int)
    /// The root itself could not be read (EPERM / EACCES). Size unknown, never 0.
    case denied
    /// The root could not be read for a reason other than permission (I/O error, not a folder).
    /// Size unknown, never 0, and not a Full Disk Access problem.
    case unreadable
}

struct FolderSizeRow: Equatable, Identifiable, Sendable {
    var path: String
    var status: FolderSizeStatus
    var id: String { path }
}

/// A parent folder (Containers / Group Containers) that could not be listed.
struct FolderListingFailure: Equatable, Sendable {
    var path: String
    var permissionDenied: Bool
}

struct FolderSizeReport: Equatable, Sendable {
    var rows: [FolderSizeRow]
    var listingFailures: [FolderListingFailure] = []

    var knownBytes: Int64 {
        rows.reduce(0) { total, row in
            switch row.status {
            case .complete(let bytes): total + bytes
            case .incomplete(let atLeast, _, _): total + atLeast
            case .denied, .unreadable: total
            }
        }
    }

    /// Text for the total row; never shows a number when nothing could be read.
    func totalText(format: (Int64) -> String) -> String {
        if isComplete { return format(knownBytes) }
        if rows.allSatisfy({ $0.status == .denied || $0.status == .unreadable }) {
            let onlyPermission = !rows.contains { $0.status == .unreadable }
                && listingFailures.allSatisfy(\.permissionDenied)
            return onlyPermission ? String(localized: "No permission; size unknown (incomplete)")
                : String(localized: "Size unknown (incomplete)")
        }
        let known = format(knownBytes)
        return String(localized: "At least \(known) (incomplete)")
    }

    var isComplete: Bool {
        listingFailures.isEmpty && rows.allSatisfy { if case .complete = $0.status { true } else { false } }
    }

    var hasDenied: Bool {
        rows.contains { $0.status == .denied }
    }

    /// Show the Full Disk Access explanation and button: a denied row, entries refused with
    /// EPERM / EACCES, or a parent folder listing refused. Other read errors do not count.
    var needsFullDiskAccess: Bool {
        if listingFailures.contains(where: \.permissionDenied) { return true }
        return rows.contains { row in
            switch row.status {
            case .denied: true
            case .incomplete(_, _, let denied): denied > 0
            case .complete, .unreadable: false
            }
        }
    }
}

enum LineFolders {
    struct Discovery: Equatable, Sendable {
        var urls: [URL]
        var failures: [FolderListingFailure]
    }

    /// Existing LINE folders: Containers/jp.naver.line.mac*, Containers/LINE.*, Group Containers/*jp.naver.line.mac.
    /// A parent that cannot be listed is recorded as a failure (ENOENT means no candidates).
    static func discover(containers: URL, groupContainers: URL) -> Discovery {
        var failures: [FolderListingFailure] = []
        func children(_ directory: URL) -> [URL] {
            do {
                return try FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [])
            } catch {
                if !isMissing(error) {
                    failures.append(FolderListingFailure(path: directory.path, permissionDenied: isPermission(error)))
                }
                return []
            }
        }
        func isDirectory(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        var found: [URL] = []
        for url in children(containers) {
            let name = url.lastPathComponent
            if (name.hasPrefix(LineThresholds.bundleIdentifier) || name.hasPrefix("LINE.")) && isDirectory(url) {
                found.append(url)
            }
        }
        for url in children(groupContainers) {
            if url.lastPathComponent.hasSuffix(LineThresholds.bundleIdentifier) && isDirectory(url) {
                found.append(url)
            }
        }
        return Discovery(urls: found.sorted { $0.path < $1.path }, failures: failures)
    }

    /// Discovery plus sizes for the current user. nil when cancelled.
    static func scanHome() -> FolderSizeReport? {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return scan(containers: library.appendingPathComponent("Containers"),
                    groupContainers: library.appendingPathComponent("Group Containers"))
    }

    static func scan(containers: URL, groupContainers: URL) -> FolderSizeReport? {
        let discovery = discover(containers: containers, groupContainers: groupContainers)
        guard var report = report(for: discovery.urls) else { return nil }
        report.listingFailures = discovery.failures
        return report
    }

    private final class Counter: @unchecked Sendable {
        var unreadable = 0
        var permissionDenied = 0
        func record(_ error: Error?) {
            unreadable += 1
            if let error, LineFolders.isPermission(error) { permissionDenied += 1 }
        }
    }

    /// nil when the folder does not exist (not listed). Only reads directory listings and file sizes.
    static func measure(_ url: URL) -> FolderSizeStatus? {
        let manager = FileManager.default
        do {
            _ = try manager.contentsOfDirectory(atPath: url.path)
        } catch {
            if isMissing(error) { return nil }
            return isPermission(error) ? .denied : .unreadable // size unknown, never shown as 0
        }
        let counter = Counter()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = manager.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [],
            errorHandler: { _, error in
                counter.record(error)
                return true
            }) else { return .unreadable }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            if Task.isCancelled { break }
            let values: URLResourceValues
            do {
                values = try item.resourceValues(forKeys: Set(keys))
            } catch {
                counter.record(error)
                continue
            }
            if values.isSymbolicLink == true { continue }
            if values.isRegularFile == true {
                if let size = values.fileSize {
                    total += Int64(size)
                } else {
                    counter.record(nil)
                }
            }
        }
        return counter.unreadable == 0
            ? .complete(bytes: total)
            : .incomplete(atLeast: total, unreadable: counter.unreadable, permissionDenied: counter.permissionDenied)
    }

    private static func posixCode(_ error: Error) -> Int32? {
        let ns = error as NSError
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            return Int32(underlying.code)
        }
        return ns.domain == NSPOSIXErrorDomain ? Int32(ns.code) : nil
    }

    static func isMissing(_ error: Error) -> Bool {
        let ns = error as NSError
        let cocoaMissing = ns.domain == NSCocoaErrorDomain
            && (ns.code == NSFileNoSuchFileError || ns.code == NSFileReadNoSuchFileError)
        return posixCode(error) == ENOENT || cocoaMissing
    }

    static func isPermission(_ error: Error) -> Bool {
        let code = posixCode(error)
        let ns = error as NSError
        return code == EPERM || code == EACCES
            || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError)
    }

    /// nil when the calculation was cancelled: a partial sum is never returned.
    static func report(for urls: [URL]) -> FolderSizeReport? {
        var rows: [FolderSizeRow] = []
        for url in urls {
            if Task.isCancelled { return nil }
            if let status = measure(url) {
                rows.append(FolderSizeRow(path: url.path, status: status))
            }
        }
        return Task.isCancelled ? nil : FolderSizeReport(rows: rows)
    }
}
