import Foundation

private let MB: Int64 = 1024 * 1024

private final class FakeProbe: ProcessProbe, @unchecked Sendable {
    var pids: [Int32]? = []
    var footprints: [Int32: FootprintRead] = [:]
    var parents: [Int32: Int32] = [:]
    var paths: [Int32: String] = [:]
    var names: [Int32: String] = [:]
    private let lock = NSLock()
    private var parentCallCount = 0

    var parentCalls: Int { lock.lock(); defer { lock.unlock() }; return parentCallCount }

    func add(_ pid: Int32, bytes: Int64 = 10 * MB, parent: Int32? = nil, path: String? = nil, name: String? = nil,
             read: FootprintRead? = nil) {
        pids?.append(pid)
        footprints[pid] = read ?? .bytes(bytes)
        if let parent { parents[pid] = parent }
        if let path { paths[pid] = path }
        if let name { names[pid] = name }
    }

    func listPids() -> [Int32]? { pids }
    func footprint(pid: Int32) -> FootprintRead { footprints[pid] ?? .exited }
    func parentPid(pid: Int32) -> Int32? {
        lock.lock()
        parentCallCount += 1
        let calls = parentCallCount
        lock.unlock()
        precondition(calls < 100_000, "parent walk did not stop")
        return parents[pid]
    }
    func executablePath(pid: Int32) -> String? { paths[pid] }
    func processName(pid: Int32) -> String? { names[pid] }
}

private func app(_ pid: Int32, _ name: String, bundle: String?, id: String? = nil, launch: Date? = nil) -> RegularApp {
    RegularApp(pid: pid, name: name, bundleIdentifier: id ?? "com.example.\(name)", bundlePath: bundle,
               launchDate: launch ?? Date(timeIntervalSince1970: 5_000))
}

private func group(_ name: String, _ bytes: Int64, pid: Int32 = 1000, background: Bool = false, id: String? = nil) -> MemoryGroup {
    MemoryGroup(id: "g\(pid)\(name)", name: name, bytes: bytes, processCount: 1, pid: pid, isBackground: background,
                bundleIdentifier: background ? nil : (id ?? "com.example.\(name)"), launchDate: nil)
}

private let launchDate = Date(timeIntervalSince1970: 5_000)

private func makeMachine(swap: UInt64, pressure: Int) -> MachineSample {
    MachineSample(physicalMemory: 16 * 1024 * UInt64(MB), swapUsed: swap, pressureLevel: pressure, diskAvailable: nil)
}

private actor QuitLog {
    var terminateCalls = 0
    var identityCalls = 0
    var machineCalls = 0
    var sleeps: [Double] = []
    var gone = false
    func noteTerminate(quits: Bool) { terminateCalls += 1; if quits { gone = true } }
    func noteIdentity() -> Bool { identityCalls += 1; return gone }
    func noteMachine() -> Int { machineCalls += 1; return machineCalls - 1 }
    func noteSleep(_ seconds: Double) { sleeps.append(seconds) }
    func markGone() { gone = true }
}

private actor ReleaseGate {
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        if released { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}

private struct FakeQuit: AppQuitControl {
    let log = QuitLog()
    var live: LineIdentity?
    var accepts = true
    var quitsOnTerminate = false
    var machines: [MachineSample] = [makeMachine(swap: 1, pressure: 2), makeMachine(swap: 1, pressure: 2)]
    var gate: ReleaseGate?

    func identity(pid: Int32) async -> LineIdentity? {
        await log.noteIdentity() ? nil : live
    }
    func requestTerminate(pid: Int32, expected: LineIdentity) async -> Bool {
        await log.noteTerminate(quits: accepts && quitsOnTerminate)
        return accepts
    }
    func machine() async -> MachineSample {
        let index = await log.noteMachine()
        return machines[min(index, machines.count - 1)]
    }
    func sleep(_ seconds: Double) async {
        await log.noteSleep(seconds)
        if let gate {
            await gate.wait()
            await log.markGone()
        }
    }
}

private actor LineLog {
    var calls = 0
    func note() { calls += 1 }
}

private struct BlockedLineControl: LineControl {
    let log = LineLog()
    let gate: ReleaseGate
    func sample() async -> LineSample? { await log.note(); await gate.wait(); return nil }
    func identity(pid: Int32) async -> LineIdentity? { nil }
    func requestTerminate(pid: Int32, expected: LineIdentity) async -> Bool { false }
    func openApp(at url: URL) async -> Bool { false }
    func sleep(_ seconds: Double) async {}
}

private struct IdleLineControl: LineControl {
    let log = LineLog()
    func sample() async -> LineSample? { await log.note(); return nil }
    func identity(pid: Int32) async -> LineIdentity? { await log.note(); return nil }
    func requestTerminate(pid: Int32, expected: LineIdentity) async -> Bool { await log.note(); return false }
    func openApp(at url: URL) async -> Bool { await log.note(); return false }
    func sleep(_ seconds: Double) async { await log.note() }
}

@main
enum MemoryUsageTests {
    static func main() async {
        let started = Date()
        testChromeStyleHelpers()
        testBundlePathRules()
        testParentWalkLimits()
        testUnreadableAndExited()
        testSameAppTwice()
        testOrderingAndTruncation()
        testOverflow()
        testProcessListFailure()
        testQuitEligibility()
        await testQuitFlow()
        await testActionExclusion()
        testAdvisor()
        await testRealSampling()
        let elapsed = Date().timeIntervalSince(started)
        precondition(elapsed < 30, "tests took \(elapsed)s")
        print("MemoryUsageTests OK (\(String(format: "%.2f", elapsed))s)")
    }

    static func testChromeStyleHelpers() {
        let probe = FakeProbe()
        let chromeExe = "/private/var/folders/ab/T/com.google.Chrome.code_sign_clone/Google Chrome.app.bundle/Contents/MacOS/Google Chrome"
        probe.add(701, bytes: 100 * MB, parent: 1, path: chromeExe)
        for pid in Int32(702)...Int32(704) {
            probe.add(pid, bytes: 50 * MB, parent: 701, path: "/private/var/folders/ab/T/x/Google Chrome Helper")
        }
        let apps = [app(701, "Google Chrome", bundle: "/Applications/Google Chrome.app")]
        let report = MemoryUsage.report(probe: probe, apps: apps)
        precondition(report.groups.count == 1, "E1 groups \(report.groups.map(\.name))")
        precondition(report.groups[0].name == "Google Chrome" && report.groups[0].processCount == 4)
        precondition(report.groups[0].bytes == 250 * MB)
        precondition(!report.groups[0].isBackground && report.unreadableCount == 0)
    }

    static func testBundlePathRules() {
        let lineApp = app(500, "LINE", bundle: "/Applications/LINE.app", id: LineThresholds.bundleIdentifier)
        let probe = FakeProbe()
        probe.add(500, parent: 1, path: "/Applications/LINE.app/Contents/MacOS/LINE")
        probe.add(510, parent: 1, path: "/Applications/LINE.app/Contents/XPCServices/Helper.xpc/Contents/MacOS/Helper")
        probe.add(511, parent: 1, path: "/Applications/LINE.app/Contents/Frameworks/LineCall.app/Contents/MacOS/LineCall")
        let report = MemoryUsage.report(probe: probe, apps: [lineApp])
        let line = report.groups.first { $0.name == "LINE" }
        precondition(line?.processCount == 3, "E2/E3 LINE count \(String(describing: line?.processCount))")
        precondition(report.groups.count == 1)

        let trap = FakeProbe()
        trap.add(500, parent: 1, path: "/Applications/LINE.app/Contents/MacOS/LINE")
        trap.add(520, parent: 1, path: "/Applications/LINE.app2/x")
        let trapReport = MemoryUsage.report(probe: trap, apps: [lineApp])
        let stray = trapReport.groups.first { $0.name == "x" }
        precondition(stray?.isBackground == true && stray?.processCount == 1, "E4 prefix trap")
        precondition(trapReport.groups.first { $0.name == "LINE" }?.processCount == 1, "E4 LINE must not absorb LINE.app2")

        let nested = FakeProbe()
        nested.add(600, parent: 1, path: "/Volumes/A/A")
        nested.add(601, parent: 1, path: "/Volumes/B/B")
        nested.add(610, parent: 1, path: "/A.app/Contents/B.app/Contents/MacOS/b")
        let apps = [app(600, "A", bundle: "/A.app"), app(601, "B", bundle: "/A.app/Contents/B.app")]
        let nestedReport = MemoryUsage.report(probe: nested, apps: apps)
        let b = nestedReport.groups.first { $0.name == "B" }
        let a = nestedReport.groups.first { $0.name == "A" }
        precondition(b?.processCount == 2 && a?.processCount == 1, "E5 longest bundle wins")
    }

    static func testParentWalkLimits() {
        let loops = FakeProbe()
        loops.add(700, parent: 701, path: "/usr/bin/p700")
        loops.add(701, parent: 700, path: "/usr/bin/p701")
        loops.add(702, parent: 702, path: "/usr/bin/p702")
        loops.add(703, parent: 704, path: "/Applications/LINE.app/Contents/MacOS/a")
        loops.add(704, parent: 703, path: "/Applications/LINE.app/Contents/MacOS/b")
        let lineApp = app(9999, "LINE", bundle: "/Applications/LINE.app", id: LineThresholds.bundleIdentifier)
        let report = MemoryUsage.report(probe: loops, apps: [lineApp])
        precondition(loops.parentCalls <= 20, "E6 parent calls \(loops.parentCalls)")
        let names = Set(report.groups.map(\.name))
        precondition(names == ["p700", "p701", "p702", "LINE"], "E6 \(names)")
        precondition(report.groups.first { $0.name == "LINE" }?.processCount == 2)

        let chain = FakeProbe()
        for index in 0...64 {
            chain.add(Int32(1000 + index), parent: Int32(1001 + index), path: "/usr/bin/c\(index)")
        }
        chain.add(1065, parent: 1, path: "/usr/bin/deep")
        let deep = app(1065, "Deep", bundle: "/Opt/Deep.app")
        let chainReport = MemoryUsage.report(probe: chain, apps: [deep])
        precondition(chainReport.groups.first { $0.name == "Deep" }?.processCount == 65, "E7 64 hops reach the app")
        let far = chainReport.groups.first { $0.name == "c0" }
        precondition(far?.isBackground == true && far?.processCount == 1, "E7 65 hops must not")
    }

    static func testUnreadableAndExited() {
        let probe = FakeProbe()
        probe.add(800, read: .denied)
        probe.add(801, read: .exited)
        probe.add(802, path: "/usr/bin/ok")
        var report = MemoryUsage.report(probe: probe, apps: [])
        precondition(report.unreadableCount == 1, "E8/E9 unreadable \(report.unreadableCount)")
        precondition(report.groups.count == 1 && report.groups[0].name == "ok")

        let exitedOnly = FakeProbe()
        exitedOnly.add(801, read: .exited)
        exitedOnly.add(802, path: "/usr/bin/ok")
        report = MemoryUsage.report(probe: exitedOnly, apps: [])
        precondition(report.unreadableCount == 0, "E9 exited process is not unreadable")

        let nameless = FakeProbe()
        nameless.add(810)
        nameless.add(811, name: "procname")
        report = MemoryUsage.report(probe: nameless, apps: [])
        precondition(report.unreadableCount == 1, "E10 \(report.unreadableCount)")
        precondition(report.groups.map(\.name) == ["procname"] && report.groups[0].isBackground)
    }

    static func testSameAppTwice() {
        let probe = FakeProbe()
        probe.add(900, bytes: 30 * MB, parent: 1, path: "/Applications/X.app/Contents/MacOS/X")
        probe.add(901, bytes: 20 * MB, parent: 1, path: "/Applications/X.app/Contents/MacOS/X")
        probe.add(902, bytes: 5 * MB, parent: 901, path: "/Applications/X.app/Contents/MacOS/helper")
        let apps = [app(900, "X", bundle: "/Applications/X.app"), app(901, "X", bundle: "/Applications/X.app")]
        let report = MemoryUsage.report(probe: probe, apps: apps)
        precondition(report.groups.count == 2, "E11 groups \(report.groups.count)")
        precondition(Set(report.groups.map(\.pid)) == [900, 901])
        precondition(report.groups.first { $0.pid == 901 }?.processCount == 2)
    }

    static func testOrderingAndTruncation() {
        let probe = FakeProbe()
        probe.add(1, parent: 0, path: "/z/Item 10")
        probe.add(2, parent: 0, path: "/z/Item 2")
        probe.add(3, path: "/z/a")
        probe.add(5, path: "/z/b")
        probe.add(9, path: "/z/a2")
        let apps = [app(3, "a", bundle: nil), app(9, "a", bundle: nil), app(5, "b", bundle: nil),
                    app(1, "Item 10", bundle: nil), app(2, "Item 2", bundle: nil)]
        let report = MemoryUsage.report(probe: probe, apps: apps)
        precondition(report.groups.map { "\($0.name)#\($0.pid)" } == ["a#3", "a#9", "b#5", "Item 2#2", "Item 10#1"],
                     "E12 \(report.groups.map { "\($0.name)#\($0.pid)" })")

        let many = FakeProbe()
        var apps10: [RegularApp] = []
        for index in 1...10 {
            let pid = Int32(100 + index)
            many.add(pid, bytes: Int64(index) * MB, path: "/z/app\(index)")
            apps10.append(app(pid, "app\(index)", bundle: nil))
        }
        let big = MemoryUsage.report(probe: many, apps: apps10)
        precondition(big.groups.count == 10 && big.shown.count == 8, "E13 shown \(big.shown.count)")
        precondition(big.shown.first?.bytes == 10 * MB && big.shown.last?.bytes == 3 * MB)
        precondition(big.rest == MemoryRest(count: 2, bytes: 3 * MB), "E13 rest \(String(describing: big.rest))")
        precondition(MemoryUsage.report(probe: probe, apps: apps).rest == nil)
    }

    static func testOverflow() {
        let probe = FakeProbe()
        probe.add(1, bytes: Int64.max, path: "/z/big")
        probe.add(2, bytes: Int64.max, path: "/z/big")
        probe.add(3, bytes: 5, path: "/z/big")
        let report = MemoryUsage.report(probe: probe, apps: [])
        precondition(report.groups.count == 1 && report.groups[0].bytes == Int64.max, "E14")
        precondition(MemoryUsage.saturatingTotal([Int64.max, 1]) == Int64.max)
        precondition(MemoryUsage.saturatingTotal([1, 2, 3]) == 6)
        let rest = MemoryReport(groups: (0..<10).map { group("g\($0)", Int64.max, pid: Int32($0)) },
                                unreadableCount: 0, listUnavailable: false)
        precondition(rest.rest?.bytes == Int64.max)
    }

    static func testProcessListFailure() {
        let failing = FakeProbe()
        failing.pids = nil
        var report = MemoryUsage.report(probe: failing, apps: [])
        precondition(report.listUnavailable && report.groups.isEmpty && report.adviceGroups == nil, "E15 nil")
        let empty = FakeProbe()
        report = MemoryUsage.report(probe: empty, apps: [])
        precondition(report.listUnavailable && report.adviceGroups == nil, "E15 empty")
        let advice = LineAdvisor.advice(uptime: 0, footprint: 1, compressed: 0, pressureLevel: 2, groups: report.adviceGroups)
        precondition(advice.recommended && advice.limitedHelp.isEmpty, "E15 advice falls back")
    }

    static func testQuitEligibility() {
        func eligibility(_ group: MemoryGroup) -> QuitEligibility {
            group.quitEligibility(ownPid: 4242, ownBundleIdentifier: "com.example.Obliterator")
        }
        precondition(eligibility(group("Chrome", 1, pid: 10)) == .allowed)
        precondition(eligibility(group("node", 1, pid: 11, background: true)) == .unavailable, "E16 background")
        precondition(eligibility(group("Obliterator", 1, pid: 4242)) == .unavailable, "E16 own pid")
        precondition(eligibility(group("Other", 1, pid: 12, id: "com.example.Obliterator")) == .unavailable, "E16 own bundle")
        precondition(eligibility(group("Finder", 1, pid: 13, id: "com.apple.finder")) == .unavailable, "E16 Finder")
        precondition(eligibility(group("LINE", 1, pid: 14, id: LineThresholds.bundleIdentifier)) == .useLineRestart, "E16 LINE")
    }

    static func testQuitFlow() async {
        let identity = LineIdentity(bundleIdentifier: "com.example.TextEdit", launchDate: launchDate)
        var target = group("TextEdit", 300 * MB, pid: 77, id: "com.example.TextEdit")
        target.launchDate = launchDate

        do {
            let control = FakeQuit(live: LineIdentity(bundleIdentifier: "com.example.Other", launchDate: launchDate))
            let result = await AppQuitter.quit(target, using: control)
            let calls = await control.log.terminateCalls
            precondition(result == .identityChanged(name: "TextEdit") && calls == 0, "E17 \(result) \(calls)")
            let gone = await AppQuitter.quit(target, using: FakeQuit(live: nil))
            precondition(gone == .identityChanged(name: "TextEdit"), "E17 gone")
            let relaunched = FakeQuit(live: LineIdentity(bundleIdentifier: "com.example.TextEdit", launchDate: Date()))
            let again = await AppQuitter.quit(target, using: relaunched)
            let relaunchCalls = await relaunched.log.terminateCalls
            precondition(again == .identityChanged(name: "TextEdit") && relaunchCalls == 0, "E17 relaunch")
        }

        do {
            let control = FakeQuit(live: identity, accepts: false)
            let result = await AppQuitter.quit(target, using: control)
            precondition(result == .refused(name: "TextEdit"), "E18 \(result)")
        }

        do {
            let control = FakeQuit(live: identity, accepts: true, quitsOnTerminate: false)
            let result = await AppQuitter.quit(target, using: control)
            precondition(result == .stillRunning(name: "TextEdit"), "E19 \(result)")
            let sleeps = await control.log.sleeps.reduce(0, +)
            precondition(sleeps >= MemoryLimits.quitTimeout && sleeps < MemoryLimits.quitTimeout + 1, "E19 slept \(sleeps)")
            let terminates = await control.log.terminateCalls
            let machines = await control.log.machineCalls
            precondition(terminates == 1 && machines == 1, "E19 only one terminate request, no after sample")
        }

        do {
            var control = FakeQuit(live: identity, accepts: true, quitsOnTerminate: true)
            control.machines = [makeMachine(swap: 900, pressure: 2), makeMachine(swap: 700, pressure: 1)]
            let result = await AppQuitter.quit(target, using: control)
            let expected = AppQuitResult.quit(name: "TextEdit", beforeBytes: 300 * MB,
                                              before: makeMachine(swap: 900, pressure: 2),
                                              after: makeMachine(swap: 700, pressure: 1))
            precondition(result == expected, "E20 \(result)")
        }
    }

    static func testActionExclusion() async {
        let identity = LineIdentity(bundleIdentifier: "com.example.TextEdit", launchDate: launchDate)
        var target = group("TextEdit", 300 * MB, pid: 77, id: "com.example.TextEdit")
        target.launchDate = launchDate
        let gate = ReleaseGate()
        var slow = FakeQuit(live: identity, accepts: true, quitsOnTerminate: false)
        slow.gate = gate
        let blocked = slow
        let coordinator = await MainActor.run { ActionCoordinator() }
        let fixedTarget = target
        let first = Task { await coordinator.quitApp(fixedTarget, using: blocked) }

        var waited = 0
        while await MainActor.run(body: { coordinator.activity }) == nil && waited < 500 {
            try? await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        let activity = await MainActor.run { coordinator.activity }
        precondition(activity == .quitting(pid: 77), "E21 first action not running: \(String(describing: activity))")

        let second = FakeQuit(live: identity, accepts: true, quitsOnTerminate: true)
        let secondResult = await coordinator.quitApp(fixedTarget, using: second)
        let secondTerminates = await second.log.terminateCalls
        precondition(secondResult == nil && secondTerminates == 0, "E21 second quit ran")
        let line = IdleLineControl()
        let lineResult = await coordinator.restartLine(using: line)
        let lineCalls = await line.log.calls
        precondition(lineResult == nil && lineCalls == 0, "E21 restart ran during quit")

        await gate.release()
        let firstResult = await first.value
        if case .quit? = firstResult {} else { preconditionFailure("E21 first action \(String(describing: firstResult))") }
        let after = await MainActor.run { coordinator.activity }
        precondition(after == nil, "E21 coordinator still busy")

        let restart = await coordinator.restartLine(using: line)
        precondition(restart == .notRunning, "E21 restart works once idle")

        let restartGate = ReleaseGate()
        let blockedLine = BlockedLineControl(gate: restartGate)
        let slowRestart = Task { await coordinator.restartLine(using: blockedLine) }
        var restartWaited = 0
        while await MainActor.run(body: { coordinator.activity }) != .restartingLine && restartWaited < 500 {
            try? await Task.sleep(for: .milliseconds(10))
            restartWaited += 1
        }
        let restartActivity = await MainActor.run { coordinator.activity }
        precondition(restartActivity == .restartingLine, "E21 reverse: restart not running: \(String(describing: restartActivity))")
        let reverse = FakeQuit(live: identity, accepts: true, quitsOnTerminate: true)
        let reverseResult = await coordinator.quitApp(fixedTarget, using: reverse)
        let reverseTerminates = await reverse.log.terminateCalls
        precondition(reverseResult == nil && reverseTerminates == 0, "E21 reverse: quit ran during restart")
        await restartGate.release()
        let restartResult = await slowRestart.value
        precondition(restartResult == .notRunning, "E21 reverse: restart finishes after release")
        let idleAfter = await MainActor.run { coordinator.activity }
        precondition(idleAfter == nil, "E21 reverse: coordinator still busy")
    }

    static func testAdvisor() {
        let lineGroup = group("LINE", 1024 * MB, pid: 1, id: LineThresholds.bundleIdentifier)
        let chrome = group("Google Chrome", 11_096 * MB, pid: 2)
        let blue = group("BlueStacks", 4_900 * MB, pid: 3)
        let vm = group("com.apple.Virtualization.VirtualMachine", 2_722 * MB, pid: 4, background: true)
        let groups = [chrome, blue, vm, lineGroup]

        var advice = LineAdvisor.advice(uptime: 3600, footprint: 1024 * MB, compressed: 0, pressureLevel: 2, groups: groups)
        precondition(!advice.recommended && advice.reasons.isEmpty, "E22 recommended \(advice)")
        precondition(advice.limitedHelp.map(\.name) == ["Google Chrome", "BlueStacks"], "E22 \(advice.limitedHelp.map(\.name))")

        let vmBig = group("VM", 9_000 * MB, pid: 4, background: true)
        advice = LineAdvisor.advice(uptime: 3600, footprint: 1, compressed: 0, pressureLevel: 4, groups: [vmBig, lineGroup])
        precondition(advice.limitedHelp.map(\.name) == ["VM"] && !advice.recommended, "E22 background counts")

        let plain = LineAdvisor.advice(uptime: 3600, footprint: 1, compressed: 0, pressureLevel: 2)
        let lineBiggest = LineAdvisor.advice(uptime: 3600, footprint: 1, compressed: 0, pressureLevel: 2,
                                             groups: [group("LINE", 5_000 * MB, pid: 1, id: LineThresholds.bundleIdentifier), chrome.with(bytes: 10 * MB)])
        precondition(lineBiggest.recommended && lineBiggest.reasons == plain.reasons && lineBiggest.limitedHelp.isEmpty,
                     "E23 \(lineBiggest)")

        precondition(plain.recommended && plain.limitedHelp.isEmpty, "E24 nil groups")
        let noLine = LineAdvisor.advice(uptime: 3600, footprint: 1, compressed: 0, pressureLevel: 2, groups: [chrome, blue])
        precondition(noLine.recommended && noLine.reasons == plain.reasons && noLine.limitedHelp.isEmpty, "E24 no LINE group")
        let emptyGroups = LineAdvisor.advice(uptime: 3600, footprint: 1, compressed: 0, pressureLevel: 2, groups: [])
        precondition(emptyGroups.recommended, "E24 empty groups")

        let hour: TimeInterval = 3600
        advice = LineAdvisor.advice(uptime: 80 * hour, footprint: 1000, compressed: 600, pressureLevel: 1, groups: groups)
        precondition(advice.recommended && advice.reasons.count == 1 && advice.limitedHelp.isEmpty, "E25 \(advice)")
        advice = LineAdvisor.advice(uptime: 80 * hour, footprint: 1000, compressed: 600, pressureLevel: 2, groups: groups)
        precondition(advice.recommended && advice.reasons.count == 1 && advice.limitedHelp.count == 2,
                     "E25 uptime reason stays when pressure advice is replaced")

        let twoLines = [group("LINE", 100 * MB, pid: 1, id: LineThresholds.bundleIdentifier),
                        group("LINE", 3_000 * MB, pid: 9, id: LineThresholds.bundleIdentifier), blue.with(bytes: 2_000 * MB)]
        advice = LineAdvisor.advice(uptime: 0, footprint: 1, compressed: 0, pressureLevel: 2, groups: twoLines)
        precondition(advice.recommended && advice.limitedHelp.isEmpty, "largest LINE group is the reference")
    }

    static func testRealSampling() async {
        let apps = await MainActor.run { MemoryUsage.regularApps() }
        let live = MemoryUsage.sample(apps: apps)
        precondition(!live.listUnavailable && live.groups.count >= 1, "E26 live groups")
        precondition(MemoryUsage.saturatingTotal(live.groups.map(\.bytes)) > 0, "E26 live total")

        let selfName = (CommandLine.arguments[0] as NSString).lastPathComponent
        let flat = MemoryUsage.sample(apps: [])
        precondition(flat.groups.contains { $0.name == selfName && $0.isBackground && $0.bytes > 0 },
                     "E26 own executable group \(selfName) missing from \(flat.groups.prefix(5).map(\.name))")
        precondition(MemoryUsage.saturatingTotal(flat.groups.map(\.bytes)) > 0)
    }
}

private extension MemoryGroup {
    func with(bytes: Int64) -> MemoryGroup {
        var copy = self
        copy.bytes = bytes
        return copy
    }
}
