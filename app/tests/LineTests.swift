import Foundation

private let MB: Int64 = 1024 * 1024

private actor FakeLog {
    var terminateCalls: [Int32] = []
    var terminated = false
    var openCalls: [URL] = []
    var sleeps: [Double] = []
    var sampleCount = 0
    func terminate(_ pid: Int32) { terminateCalls.append(pid); terminated = true }
    func open(_ url: URL) { openCalls.append(url) }
    func sleep(_ seconds: Double) { sleeps.append(seconds) }
    func nextSample() -> Int { sampleCount += 1; return sampleCount }
}

private struct FakeControl: LineControl {
    let log = FakeLog()
    var samples: [LineSample?]
    var quitsAfterTerminate: Bool
    var openSucceeds = true
    /// Another process now owns the sampled pid.
    var pidReused = false

    func sample() async -> LineSample? {
        let index = await log.nextSample() - 1
        return index < samples.count ? samples[index] : nil
    }
    func identity(pid: Int32) async -> LineIdentity? {
        if pidReused { return LineIdentity(bundleIdentifier: "com.example.other", launchDate: Date()) }
        if quitsAfterTerminate, await log.terminated { return nil }
        return LineIdentity(bundleIdentifier: LineThresholds.bundleIdentifier, launchDate: launch)
    }
    func requestTerminate(pid: Int32, expected: LineIdentity) async -> Bool {
        await log.terminate(pid)
        return true
    }
    func openApp(at url: URL) async -> Bool { await log.open(url); return openSucceeds }
    func sleep(_ seconds: Double) async { await log.sleep(seconds) }
}

private let launch = Date(timeIntervalSince1970: 1_000_000)

private func lineSample(pid: Int32, bundle: URL? = URL(fileURLWithPath: "/Applications/LINE.app")) -> LineSample {
    LineSample(pid: pid, uptime: 100, footprintBytes: 1000 * MB, compressedBytes: 400 * MB, bundleURL: bundle, launchDate: launch)
}

@main
enum LineTests {
    static func main() async {
        let started = Date()
        testTopParser()
        testAdvisor()
        testFolders()
        testErrorClassification()
        await testRestart()
        await testCancellation()
        let elapsed = Date().timeIntervalSince(started)
        precondition(elapsed < 10, "tests took \(elapsed)s")
        print("LineTests OK (\(String(format: "%.2f", elapsed))s)")
    }

    // MARK: top parser

    static func topOutput(pid: Int, mem: String, cmprs: String) -> String {
        """
        Processes: 600 total, 3 running
        Load Avg: 2.0, 2.1, 2.2
        Disks: 1/3866G read, 1/1136G written.

        PID   MEM   CMPRS
        \(pid)  \(mem)  \(cmprs)
        """
    }

    static func testTopParser() {
        func parse(_ cmprs: String, pid: Int32 = 4242) -> Int64? {
            LineTopParser.compressedBytes(from: topOutput(pid: Int(pid), mem: "1434M", cmprs: cmprs), pid: pid)
        }
        precondition(parse("1379M") == 1379 * MB)
        precondition(parse("0B") == 0)
        precondition(parse("512K") == 512 * 1024)
        precondition(parse("2G") == 2 * 1024 * MB)
        precondition(parse("1.5G") == Int64(1.5 * Double(1024 * MB)))
        precondition(parse("12M+") == 12 * MB)
        precondition(parse("3K-") == 3 * 1024)
        precondition(parse("abc") == nil)
        precondition(LineTopParser.parseSize("1e30G") == nil)
        precondition(parse("") == nil)

        // header only, no data row
        let headerOnly = "Processes: 1\n\nPID   MEM   CMPRS\n"
        precondition(LineTopParser.compressedBytes(from: headerOnly, pid: 4242) == nil)
        precondition(LineTopParser.compressedBytes(from: "", pid: 4242) == nil)
        precondition(LineTopParser.compressedBytes(from: "no header here\n4242 1M 1M", pid: 4242) == nil)
        // pid mismatch
        precondition(LineTopParser.compressedBytes(
            from: topOutput(pid: 99, mem: "1M", cmprs: "1M"), pid: 4242) == nil)
        // real shape: last row is used
        let twoRows = "PID   MEM   CMPRS\n4242  1M  1M\n4242  9M  8M\n"
        precondition(LineTopParser.compressedBytes(from: twoRows, pid: 4242) == 8 * MB)
        print("topParser ok")
    }

    // MARK: advisor

    static func testAdvisor() {
        let hour: TimeInterval = 3600
        // 72h / 0.5 boundaries
        var advice = LineAdvisor.advice(uptime: 72 * hour, footprint: 1000, compressed: 500, pressureLevel: 1)
        precondition(advice.recommended && advice.reasons.count == 1)
        advice = LineAdvisor.advice(uptime: 72 * hour - 1, footprint: 1000, compressed: 500, pressureLevel: 1)
        precondition(!advice.recommended && advice.reasons.isEmpty)
        advice = LineAdvisor.advice(uptime: 72 * hour, footprint: 1000, compressed: 499, pressureLevel: 1)
        precondition(!advice.recommended)
        // compressed unreadable: only pressure counts
        advice = LineAdvisor.advice(uptime: 500 * hour, footprint: 1000, compressed: nil, pressureLevel: 1)
        precondition(!advice.recommended)
        advice = LineAdvisor.advice(uptime: 500 * hour, footprint: 1000, compressed: nil, pressureLevel: 2)
        precondition(advice.recommended && advice.reasons.count == 1)
        // pressure 2 and 4 alone
        precondition(LineAdvisor.advice(uptime: 0, footprint: 1, compressed: 0, pressureLevel: 2).recommended)
        precondition(LineAdvisor.advice(uptime: 0, footprint: 1, compressed: 0, pressureLevel: 4).recommended)
        // nothing matches
        advice = LineAdvisor.advice(uptime: 1 * hour, footprint: 1000, compressed: 900, pressureLevel: 1)
        precondition(!advice.recommended && advice.reasons.isEmpty)
        // both conditions: two reasons
        advice = LineAdvisor.advice(uptime: 100 * hour, footprint: 1000, compressed: 800, pressureLevel: 4)
        precondition(advice.recommended && advice.reasons.count == 2)
        // pressure unknown
        precondition(!LineAdvisor.advice(uptime: 0, footprint: 1, compressed: 0, pressureLevel: nil).recommended)
        print("advisor ok")
    }

    // MARK: folders

    static func testFolders() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("line-tests-\(UUID().uuidString)", isDirectory: true)
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            chmodRecursively(root)
            try? fm.removeItem(at: root)
        }

        // complete
        let full = root.appendingPathComponent("full")
        try! fm.createDirectory(at: full.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try! Data(count: 1000).write(to: full.appendingPathComponent("a.bin"))
        try! Data(count: 234).write(to: full.appendingPathComponent("sub/b.bin"))
        try! fm.createSymbolicLink(at: full.appendingPathComponent("link"), withDestinationURL: full.appendingPathComponent("a.bin"))
        precondition(LineFolders.measure(full) == .complete(bytes: 1234),
                     "got \(String(describing: LineFolders.measure(full)))")

        // incomplete: one unreadable subdirectory
        let partial = root.appendingPathComponent("partial")
        try! fm.createDirectory(at: partial.appendingPathComponent("locked"), withIntermediateDirectories: true)
        try! Data(count: 100).write(to: partial.appendingPathComponent("ok.bin"))
        try! Data(count: 50).write(to: partial.appendingPathComponent("locked/hidden.bin"))
        chmod(partial.appendingPathComponent("locked").path, 0o000)
        if case .incomplete(let atLeast, let unreadable, let permissionDenied)? = LineFolders.measure(partial) {
            precondition(atLeast == 100 && unreadable >= 1 && permissionDenied >= 1,
                         "atLeast=\(atLeast) unreadable=\(unreadable) denied=\(permissionDenied)")
        } else {
            preconditionFailure("expected incomplete, got \(String(describing: LineFolders.measure(partial)))")
        }

        // denied: root itself unreadable
        let denied = root.appendingPathComponent("denied")
        try! fm.createDirectory(at: denied, withIntermediateDirectories: true)
        try! Data(count: 10).write(to: denied.appendingPathComponent("x.bin"))
        chmod(denied.path, 0o000)
        precondition(LineFolders.measure(denied) == .denied)

        // unreadable (not permission): root is a regular file (ENOTDIR)
        let notFolder = root.appendingPathComponent("not-a-folder")
        try! Data(count: 10).write(to: notFolder)
        let notFolderStatus = LineFolders.measure(notFolder)
        precondition(notFolderStatus == .unreadable, "got \(String(describing: notFolderStatus))")
        let unreadableReport = FolderSizeReport(rows: [FolderSizeRow(path: notFolder.path, status: .unreadable)])
        precondition(!unreadableReport.needsFullDiskAccess && !unreadableReport.hasDenied && unreadableReport.knownBytes == 0)
        precondition(unreadableReport.totalText(format: { "\($0)B" }) == "Size unknown (incomplete)")

        // missing: not listed
        let missing = root.appendingPathComponent("missing")
        precondition(LineFolders.measure(missing) == nil)
        let report = LineFolders.report(for: [full, partial, denied, missing])!
        precondition(report.rows.map(\.path) == [full.path, partial.path, denied.path])
        precondition(!report.isComplete && report.hasDenied)
        precondition(report.knownBytes == 1234 + 100)
        precondition(LineFolders.report(for: [full])!.isComplete)

        // total text
        func fmt(_ n: Int64) -> String { "\(n)B" }
        let completeRow = FolderSizeRow(path: "a", status: .complete(bytes: 5))
        let partialRow = FolderSizeRow(path: "b", status: .incomplete(atLeast: 7, unreadable: 1, permissionDenied: 1))
        let deniedRow = FolderSizeRow(path: "c", status: .denied)
        precondition(FolderSizeReport(rows: [completeRow, completeRow]).totalText(format: fmt) == "10B")
        precondition(FolderSizeReport(rows: [completeRow, partialRow, deniedRow]).totalText(format: fmt) == "At least 12B (incomplete)")
        let allDenied = FolderSizeReport(rows: [deniedRow, deniedRow]).totalText(format: fmt)
        precondition(allDenied == "No permission; size unknown (incomplete)" && !allDenied.contains("0"), allDenied)

        let mixed = FolderSizeReport(rows: [deniedRow, FolderSizeRow(path: "e", status: .unreadable)])
        precondition(mixed.totalText(format: fmt) == "Size unknown (incomplete)" && mixed.needsFullDiskAccess)

        // discovery patterns
        let containers = root.appendingPathComponent("Containers")
        let groups = root.appendingPathComponent("Group Containers")
        for name in ["jp.naver.line.mac", "jp.naver.line.mac.extra", "LINE.thing", "other.app", "xLINE.no"] {
            try! fm.createDirectory(at: containers.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        for name in ["ABCDE.jp.naver.line.mac", "ABCDE.other", "jp.naver.line.mac.suffix"] {
            try! fm.createDirectory(at: groups.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let discovery = LineFolders.discover(containers: containers, groupContainers: groups)
        precondition(discovery.failures.isEmpty)
        let found = discovery.urls.map(\.lastPathComponent)
        precondition(Set(found) == ["jp.naver.line.mac", "jp.naver.line.mac.extra", "LINE.thing", "ABCDE.jp.naver.line.mac"],
                     "found \(found)")
        precondition(LineFolders.report(for: [full]) != nil)
        let none = LineFolders.discover(containers: root.appendingPathComponent("nope"), groupContainers: root.appendingPathComponent("nope2"))
        precondition(none.urls.isEmpty && none.failures.isEmpty, "ENOENT parent must not be a failure")

        // one parent unreadable (chmod 000), the other readable with a LINE folder
        let lockedParent = root.appendingPathComponent("LockedContainers")
        try! fm.createDirectory(at: lockedParent.appendingPathComponent("jp.naver.line.mac"), withIntermediateDirectories: true)
        let okGroups = root.appendingPathComponent("OkGroups")
        let okLine = okGroups.appendingPathComponent("G.jp.naver.line.mac")
        try! fm.createDirectory(at: okLine, withIntermediateDirectories: true)
        try! Data(count: 321).write(to: okLine.appendingPathComponent("f.bin"))
        chmod(lockedParent.path, 0o000)
        let split = LineFolders.scan(containers: lockedParent, groupContainers: okGroups)!
        precondition(split.rows.map { URL(fileURLWithPath: $0.path).lastPathComponent } == ["G.jp.naver.line.mac"], "\(split.rows)")
        precondition(split.knownBytes == 321)
        precondition(split.listingFailures.count == 1 && split.listingFailures[0].permissionDenied
                     && split.listingFailures[0].path.hasSuffix("LockedContainers"), "\(split.listingFailures)")
        precondition(!split.isComplete && split.needsFullDiskAccess)
        precondition(split.totalText(format: fmt) == "At least 321B (incomplete)")

        // needsFullDiskAccess cases
        let deniedRoot = FolderSizeReport(rows: [deniedRow])
        let deniedSub = FolderSizeReport(rows: [partialRow])
        let nonPermission = FolderSizeReport(rows: [FolderSizeRow(path: "d", status: .incomplete(atLeast: 1, unreadable: 2, permissionDenied: 0))])
        let listingDenied = FolderSizeReport(rows: [completeRow], listingFailures: [FolderListingFailure(path: "p", permissionDenied: true)])
        let listingOther = FolderSizeReport(rows: [completeRow], listingFailures: [FolderListingFailure(path: "p", permissionDenied: false)])
        precondition(deniedRoot.needsFullDiskAccess)
        precondition(deniedSub.needsFullDiskAccess)
        precondition(listingDenied.needsFullDiskAccess && !listingDenied.isComplete)
        precondition(!nonPermission.needsFullDiskAccess && !nonPermission.isComplete)
        precondition(!listingOther.needsFullDiskAccess && !listingOther.isComplete)
        precondition(!FolderSizeReport(rows: [completeRow]).needsFullDiskAccess)
        print("folders ok")
    }

    // MARK: error classification (Cocoa codes count only in the Cocoa domain)

    static func testErrorClassification() {
        let other = "com.example.other"
        precondition(!LineFolders.isMissing(NSError(domain: other, code: NSFileNoSuchFileError)))
        precondition(!LineFolders.isMissing(NSError(domain: other, code: NSFileReadNoSuchFileError)))
        precondition(LineFolders.isMissing(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)))
        precondition(!LineFolders.isPermission(NSError(domain: other, code: NSFileReadNoPermissionError)))
        precondition(LineFolders.isPermission(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)))
        precondition(LineFolders.isPermission(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
        precondition(LineFolders.isMissing(NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                                                   userInfo: [NSUnderlyingErrorKey: underlying])))
        print("error classification ok")
    }

    static func testCancellation() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("line-cancel-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let task = Task.detached { () -> FolderSizeReport? in
            while !Task.isCancelled { await Task.yield() }
            return LineFolders.report(for: [dir])
        }
        task.cancel()
        let result = await task.value
        precondition(result == nil, "cancelled scan returned a report")
        print("cancel ok")
    }

    static func chmodRecursively(_ url: URL) {
        chmod(url.path, 0o755)
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return }
        for item in items {
            let child = url.appendingPathComponent(item)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue {
                chmodRecursively(child)
            }
        }
    }

    // MARK: restart flow

    static func testRestart() async {
        let before = lineSample(pid: 100)
        let after = lineSample(pid: 200)

        // not terminated within 20s: no open, no further sample
        do {
            let control = FakeControl(samples: [before], quitsAfterTerminate: false)
            let result = await LineRestarter.restart(using: control)
            precondition(result == .notTerminated(before: before), "\(result)")
            let v1 = await control.log.openCalls.isEmpty
            precondition(v1)
            let v2 = await control.log.terminateCalls
            precondition(v2 == [100])
            let slept = await control.log.sleeps.reduce(0, +)
            precondition(slept >= LineThresholds.terminateTimeout && slept < LineThresholds.terminateTimeout + 1, "slept \(slept)")
            let v3 = await control.log.sampleCount
            precondition(v3 == 1)
        }

        // terminated: open once, before/after returned
        do {
            let control = FakeControl(samples: [before, after], quitsAfterTerminate: true)
            let result = await LineRestarter.restart(using: control)
            precondition(result == .restarted(before: before, after: after), "\(result)")
            let v4 = await control.log.openCalls
            precondition(v4 == [URL(fileURLWithPath: "/Applications/LINE.app")])
            let v5 = await control.log.sleeps
            precondition(v5.contains(LineThresholds.relaunchDelay))
        }

        // after pid equals before pid → not ready
        do {
            let control = FakeControl(samples: [before, before], quitsAfterTerminate: true)
            let result = await LineRestarter.restart(using: control)
            precondition(result == .notReady(before: before), "\(result)")
            let v6 = await control.log.openCalls.count
            precondition(v6 == 1)
        }

        // after sample fails → not ready
        do {
            let control = FakeControl(samples: [before, nil], quitsAfterTerminate: true)
            let result = await LineRestarter.restart(using: control)
            precondition(result == .notReady(before: before), "\(result)")
        }

        // not running
        do {
            let control = FakeControl(samples: [nil], quitsAfterTerminate: true)
            let result = await LineRestarter.restart(using: control)
            precondition(result == .notRunning)
            let v7 = await control.log.terminateCalls.isEmpty
            precondition(v7)
        }

        // unknown bundle URL: do not quit
        do {
            let noURL = lineSample(pid: 100, bundle: nil)
            let control = FakeControl(samples: [noURL], quitsAfterTerminate: true)
            let result = await LineRestarter.restart(using: control)
            precondition(result == .appNotFound(before: noURL))
            let v8 = await control.log.terminateCalls.isEmpty
            precondition(v8)
        }

        // pid reused by another process: no terminate sent to it, nothing waited on
        do {
            var control = FakeControl(samples: [before, after], quitsAfterTerminate: true)
            control.pidReused = true
            _ = await LineRestarter.restart(using: control)
            let calls = await control.log.terminateCalls
            precondition(calls.isEmpty, "terminate sent to replacement: \(calls)")
        }

        // notReady is completed by a later sample of a new process
        do {
            let result = LineRestartResult.notReady(before: before)
            precondition(result.updated(with: after) == .restarted(before: before, after: after))
            precondition(result.updated(with: before) == result)
            precondition(result.updated(with: nil) == result)
            let other = LineRestartResult.notRunning
            precondition(other.updated(with: after) == other)
        }

        // open fails
        do {
            var control = FakeControl(samples: [before, after], quitsAfterTerminate: true)
            control.openSucceeds = false
            let result = await LineRestarter.restart(using: control)
            precondition(result == .openFailed(before: before), "\(result)")
        }
        print("restart ok")
    }
}
