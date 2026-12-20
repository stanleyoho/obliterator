import Foundation

private let releaseURL = "https://github.com/stanleyoho/obliterator/releases/tag/v1.2.0"
private let base = Date(timeIntervalSince1970: 1_800_000_000)

private final class MemoryStore: UpdateStore, @unchecked Sendable {
    var values: [String: Any] = [:]
    func object(forKey defaultName: String) -> Any? { values[defaultName] }
    func bool(forKey defaultName: String) -> Bool {
        switch values[defaultName] {
        case let value as Bool: return value
        case let value as String: return ["yes", "true", "1"].contains(value.lowercased())
        case let value as Int: return value != 0
        default: return false
        }
    }
    func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    func removeObject(forKey defaultName: String) { values.removeValue(forKey: defaultName) }
}

private final class Clock: @unchecked Sendable {
    var date = base
}

private final class Stub: UpdateHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    var handler: @Sendable (URLRequest) async throws -> UpdateHTTPResponse = { _ in
        UpdateHTTPResponse(status: 200, body: Data())
    }
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    private func record(_ request: URLRequest) {
        lock.lock()
        recorded.append(request)
        lock.unlock()
    }
    func send(_ request: URLRequest) async throws -> UpdateHTTPResponse {
        record(request)
        return try await handler(request)
    }
}

private func releaseJSON(tag: String = "v1.2.0", url: String = releaseURL, extra: String = "") -> Data {
    Data("{\"tag_name\":\"\(tag)\",\"html_url\":\"\(url)\"\(extra)}".utf8)
}

private func ok(_ body: Data) -> @Sendable (URLRequest) async throws -> UpdateHTTPResponse {
    { _ in UpdateHTTPResponse(status: 200, body: body) }
}

@MainActor
private struct Rig {
    let store = MemoryStore()
    let stub = Stub()
    let clock = Clock()
    let checker: UpdateChecker

    init(current: String? = "1.0.0", body: Data? = releaseJSON(), prepare: (MemoryStore) -> Void = { _ in }) {
        let clock = self.clock
        checker = UpdateChecker(store: store, client: stub, currentVersion: current, now: { clock.date })
        if let body { stub.handler = ok(body) }
        prepare(store)
    }

    var stored: (version: String?, url: String?) {
        (store.values[UpdateChecker.latestVersionKey] as? String, store.values[UpdateChecker.latestURLKey] as? String)
    }
}

@main
enum UpdateCheckerTests {
    @MainActor
    static func main() async {
        testVersionParsing()
        testVersionOrdering()
        testUrlAllowlist()
        await testRequestShape()
        await testSwitchOff()
        await testSwitchValueTypes()
        await testFrequency()
        await testLastCheckWrittenBeforeRequest()
        await testNoSecondRequestWhileInFlight()
        await testCurrentVersionUnusable()
        await testResponseFieldTypes()
        await testDraftAndPrereleaseIgnored()
        await testBodySizeLimit()
        await testFailureClassesCountAsOneCheck()
        await testSwitchOffWhileRequestRuns()
        await testSameOrOlderVersionClearsStored()
        await testInvalidResponseKeepsStored()
        testBannerConditions()
        testSkipThisVersion()
        print("UpdateCheckerTests OK")
    }

    static func testVersionParsing() {
        precondition(UpdateVersion("1.2.3")?.text == "1.2.3", "plain")
        precondition(UpdateVersion("v1.2.3")?.text == "1.2.3", "v prefix")
        precondition(UpdateVersion("v01.002.003")?.text == "1.2.3", "leading zeros")
        precondition(UpdateVersion("v01.002.003") == UpdateVersion("1.2.3"), "leading zeros equal")
        precondition(UpdateVersion("0.0.0")?.isZero == true, "zero")
        precondition(UpdateVersion("99999999999999999999.0.0")?.text == "99999999999999999999.0.0", "20 digits")
        for bad in ["1.2.3-beta", "v1.2", "1.2.3.4", " 1.2.3", "1.2.3 ", "1.2.3\n", "", "v", "1..3", "a.b.c", "V1.2.3", "1.2.٣", "vv1.2.3", "-1.2.3"] {
            precondition(UpdateVersion(bad) == nil, "rejects \(bad.debugDescription)")
        }
        precondition(UpdateVersion(nil) == nil, "nil")
    }

    static func testVersionOrdering() {
        func v(_ text: String) -> UpdateVersion { UpdateVersion(text)! }
        precondition(v("1.10.0") > v("1.9.9"), "numeric not string")
        precondition(v("2.0.0") > v("1.99.99"), "major")
        precondition(v("99999999999999999999.0.0") > v("1.0.0"), "20 digit segment")
        precondition(v("1.0.0") < v("99999999999999999999.0.0"), "20 digit segment reverse")
        precondition(!(v("1.2.3") < v("01.02.03")) && !(v("1.2.3") > v("01.02.03")), "equal with zeros")
        precondition(v("1.0.1") > v("1.0.0") && v("1.0.0") < v("1.0.1"), "patch")
        precondition(v("0.9.0") < v("0.10.0"), "minor 9 < 10")
    }

    @MainActor
    static func testUrlAllowlist() {
        let prefix = "https://github.com/stanleyoho/obliterator/releases/"
        precondition(UpdateChecker.validatedReleaseURL(prefix + "tag/v1.2.0") != nil, "valid tag url")
        precondition(UpdateChecker.validatedReleaseURL(prefix) != nil, "prefix only")
        let rejected = [
            "http://github.com/stanleyoho/obliterator/releases/tag/v1",
            "https://github.com/stanleyoho/obliterator/release/tag/v1",
            "https://github.com/stanleyoho/obliterator",
            "https://evil.example/stanleyoho/obliterator/releases/",
            "https://github.com.evil.example/stanleyoho/obliterator/releases/",
            "https://github.com/stanleyoho/obliterator-evil/releases/tag/v1",
            "https://github.com/Stanleyoho/obliterator/releases/tag/v1",
            prefix + "../../evil",
            prefix + "tag/..",
            prefix + "tag/../x",
            prefix + "%2e%2e/x",
            prefix + "%2E%2E/x",
            prefix + "tag/%2e%2e",
            prefix + "./x",
            prefix + "%2e/x",
            prefix + "a\\b",
            prefix + "a%5Cb",
            "",
            "javascript:alert(1)",
            "file:///etc/passwd",
        ]
        for text in rejected { precondition(UpdateChecker.validatedReleaseURL(text) == nil, "rejects \(text)") }
    }

    @MainActor
    static func testRequestShape() async {
        let rig = Rig(current: "1.0.0")
        await rig.checker.checkIfDue()
        precondition(rig.stub.requests.count == 1, "one request")
        let request = rig.stub.requests[0]
        precondition(request.httpMethod == "GET", "method \(String(describing: request.httpMethod))")
        precondition(request.url?.absoluteString == "https://api.github.com/repos/stanleyoho/obliterator/releases/latest", "url")
        precondition(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json", "accept")
        precondition(request.value(forHTTPHeaderField: "User-Agent") == "Obliterator/1.0.0", "user agent")
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil, "no authorization")
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil, "no cookie")
        precondition(request.httpShouldHandleCookies == false, "cookies off")
        precondition(request.timeoutInterval == 15, "timeout \(request.timeoutInterval)")
        precondition(request.allHTTPHeaderFields?.keys.sorted() == ["Accept", "User-Agent"], "only two headers")
        precondition(request.httpBody == nil && request.httpBodyStream == nil, "no body")
    }

    @MainActor
    static func testSwitchOff() async {
        let off = Rig { $0.set(false, forKey: "checkForUpdates") }
        await off.checker.checkIfDue()
        precondition(off.stub.requests.isEmpty, "switch off: no request")
        precondition(off.store.values["updateLastCheck"] == nil, "switch off: no lastCheck write")

        let stale = Rig {
            $0.set(false, forKey: "checkForUpdates")
            $0.set("1.2.0", forKey: "updateLatestVersion")
            $0.set(releaseURL, forKey: "updateLatestURL")
        }
        precondition(stale.checker.notice() == nil, "switch off hides stored newer version")
        stale.store.set(true, forKey: "checkForUpdates")
        precondition(stale.checker.notice()?.version == "1.2.0", "switch on shows stored newer version")
    }

    @MainActor
    static func testSwitchValueTypes() async {
        let absent = Rig()
        await absent.checker.checkIfDue()
        precondition(absent.stub.requests.count == 1, "absent key means on")

        let launchArgument = Rig { $0.set("NO", forKey: "checkForUpdates") }
        await launchArgument.checker.checkIfDue()
        precondition(launchArgument.stub.requests.isEmpty, "string NO means off")
        precondition(!launchArgument.checker.isEnabled, "isEnabled false for NO")

        let on = Rig { $0.set(true, forKey: "checkForUpdates") }
        await on.checker.checkIfDue()
        precondition(on.stub.requests.count == 1, "true means on")
    }

    @MainActor
    static func testFrequency() async {
        let cases: [(String, Any?, TimeInterval, Int)] = [
            ("no lastCheck is due", nil, 0, 1),
            ("same instant not due", base, 0, 0),
            ("1 hour not due", base, 3600, 0),
            ("86399 s not due", base, 86_399, 0),
            ("86400 s due", base, 86_400, 1),
            ("25 h due", base, 90_000, 1),
            ("clock went backwards is due", base.addingTimeInterval(1), 0, 1),
            ("far future is due", base.addingTimeInterval(10 * 86_400), 0, 1),
            ("string lastCheck is due", "2026-12-20", 0, 1),
            ("number lastCheck is due", 5, 0, 1),
        ]
        for (name, lastCheck, elapsed, expected) in cases {
            let rig = Rig { if let lastCheck { $0.set(lastCheck, forKey: "updateLastCheck") } }
            rig.clock.date = base.addingTimeInterval(elapsed)
            await rig.checker.checkIfDue()
            precondition(rig.stub.requests.count == expected, "\(name): \(rig.stub.requests.count) requests")
        }
    }

    @MainActor
    static func testLastCheckWrittenBeforeRequest() async {
        let rig = Rig()
        let seen = Seen()
        let store = rig.store
        rig.stub.handler = { _ in
            let value = await MainActor.run { store.values["updateLastCheck"] as? Date }
            seen.value = value
            throw URLError(.notConnectedToInternet)
        }
        await rig.checker.checkIfDue()
        precondition(seen.value == base, "lastCheck already written when the request is sent: \(String(describing: seen.value))")
        precondition(rig.store.values["updateLastCheck"] as? Date == base, "lastCheck kept after failure")
    }

    @MainActor
    static func testNoSecondRequestWhileInFlight() async {
        let rig = Rig()
        let gate = Gate()
        let stub = rig.stub
        rig.stub.handler = { _ in
            if stub.requests.count == 1 { await gate.wait() }
            return UpdateHTTPResponse(status: 200, body: releaseJSON())
        }
        let first = Task { @MainActor in await rig.checker.checkIfDue() }
        while rig.stub.requests.isEmpty { await Task.yield() }
        rig.clock.date = base.addingTimeInterval(3 * 86_400)
        await rig.checker.checkIfDue()
        precondition(rig.stub.requests.count == 1, "second call while in flight sends nothing (\(rig.stub.requests.count))")
        await gate.open()
        await first.value
        precondition(rig.stub.requests.count == 1, "still one request")
        precondition(rig.stored.version == "1.2.0", "first request result stored")

        let twin = Rig()
        let twinGate = Gate()
        let twinStub = twin.stub
        twin.stub.handler = { _ in
            if twinStub.requests.count == 1 { await twinGate.wait() }
            return UpdateHTTPResponse(status: 200, body: releaseJSON())
        }
        async let a: Void = twin.checker.checkIfDue()
        async let b: Void = twin.checker.checkIfDue()
        while twin.stub.requests.isEmpty { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        await twinGate.open()
        _ = await (a, b)
        precondition(twin.stub.requests.count == 1, "two simultaneous calls send one request (\(twin.stub.requests.count))")
    }

    @MainActor
    static func testCurrentVersionUnusable() async {
        for current in [nil, "0.0.0", "00.0.000", "garbage", "", "1.0", "1.0.0-rc.1"] as [String?] {
            let rig = Rig(current: current) { $0.set("9.9.9", forKey: "updateLatestVersion"); $0.set(releaseURL, forKey: "updateLatestURL") }
            await rig.checker.checkIfDue()
            precondition(rig.stub.requests.isEmpty, "no request for current \(String(describing: current))")
            precondition(rig.checker.notice() == nil, "no banner for current \(String(describing: current))")
            precondition(rig.store.values["updateLastCheck"] == nil, "no lastCheck write for \(String(describing: current))")
        }
    }

    @MainActor
    static func testResponseFieldTypes() async {
        let cases: [(String, Data)] = [
            ("tag_name missing", Data("{\"html_url\":\"\(releaseURL)\"}".utf8)),
            ("tag_name number", Data("{\"tag_name\":120,\"html_url\":\"\(releaseURL)\"}".utf8)),
            ("html_url missing", Data("{\"tag_name\":\"v1.2.0\"}".utf8)),
            ("html_url number", Data("{\"tag_name\":\"v1.2.0\",\"html_url\":5}".utf8)),
            ("prerelease string true", releaseJSON(extra: ",\"prerelease\":\"true\"")),
            ("prerelease number", releaseJSON(extra: ",\"prerelease\":1")),
            ("prerelease null", releaseJSON(extra: ",\"prerelease\":null")),
            ("draft string", releaseJSON(extra: ",\"draft\":\"false\"")),
            ("not json", Data("<html>rate limited</html>".utf8)),
            ("json array", Data("[{\"tag_name\":\"v1.2.0\",\"html_url\":\"\(releaseURL)\"}]".utf8)),
            ("json string", Data("\"v1.2.0\"".utf8)),
            ("empty body", Data()),
            ("tag unparsable", releaseJSON(tag: "1.2.3-beta")),
            ("tag two parts", releaseJSON(tag: "v1.2")),
            ("url outside allowlist", releaseJSON(url: "https://evil.example/stanleyoho/obliterator/releases/tag/v1.2.0")),
            ("url dot dot", releaseJSON(url: "https://github.com/stanleyoho/obliterator/releases/%2e%2e/evil")),
        ]
        for (name, body) in cases {
            let rig = Rig(body: body) { $0.set("1.1.0", forKey: "updateLatestVersion"); $0.set(releaseURL, forKey: "updateLatestURL") }
            await rig.checker.checkIfDue()
            precondition(rig.stub.requests.count == 1, "\(name): one request")
            precondition(rig.stored.version == "1.1.0" && rig.stored.url == releaseURL, "\(name): stored info unchanged")
        }
        let empty = Rig(body: Data("[]".utf8))
        await empty.checker.checkIfDue()
        precondition(empty.checker.notice() == nil && empty.stored.version == nil, "array body shows no banner")
        let good = Rig(body: releaseJSON(extra: ",\"draft\":false,\"prerelease\":false"))
        await good.checker.checkIfDue()
        precondition(good.stored.version == "1.2.0" && good.stored.url == releaseURL, "boolean flags accepted")
        precondition(good.checker.notice() == UpdateNotice(version: "1.2.0", url: URL(string: releaseURL)!), "banner for good response")
    }

    @MainActor
    static func testDraftAndPrereleaseIgnored() async {
        for (name, extra) in [("draft", ",\"draft\":true"), ("prerelease", ",\"prerelease\":true"), ("both", ",\"draft\":true,\"prerelease\":true")] {
            let rig = Rig(body: releaseJSON(tag: "v9.0.0", extra: extra))
            await rig.checker.checkIfDue()
            precondition(rig.stub.requests.count == 1, "\(name): one request")
            precondition(rig.stored.version == nil && rig.checker.notice() == nil, "\(name): ignored")
        }
        let keep = Rig(body: releaseJSON(tag: "v9.0.0", extra: ",\"prerelease\":true")) {
            $0.set("1.2.0", forKey: "updateLatestVersion"); $0.set(releaseURL, forKey: "updateLatestURL")
        }
        await keep.checker.checkIfDue()
        precondition(keep.stored.version == "1.2.0", "prerelease does not replace stored release")
    }

    @MainActor
    static func testBodySizeLimit() async {
        let json = releaseJSON()
        let limit = 1_048_576
        let exact = json + Data(repeating: 0x20, count: limit - json.count)
        precondition(exact.count == limit, "fixture exact size")
        let accepted = Rig(body: exact)
        await accepted.checker.checkIfDue()
        precondition(accepted.stored.version == "1.2.0", "exactly 1 MiB accepted")

        let over = json + Data(repeating: 0x20, count: limit + 1 - json.count)
        precondition(over.count == limit + 1, "fixture over size")
        let rejected = Rig(body: over)
        await rejected.checker.checkIfDue()
        precondition(rejected.stored.version == nil && rejected.checker.notice() == nil, "1 MiB + 1 byte rejected")

        let truncatedValid = Data("{\"tag_name\":\"v1.2.0\",\"html_url\":\"\(releaseURL)\",\"pad\":\"".utf8)
            + Data(repeating: 0x61, count: limit + 1 - 70) + Data("\"}".utf8)
        let huge = Rig(body: truncatedValid)
        await huge.checker.checkIfDue()
        precondition(huge.stored.version == nil, "oversize body is never parsed")
    }

    @MainActor
    static func testFailureClassesCountAsOneCheck() async {
        let failures: [(String, @Sendable (URLRequest) async throws -> UpdateHTTPResponse)] = [
            ("offline", { _ in throw URLError(.notConnectedToInternet) }),
            ("404", { _ in UpdateHTTPResponse(status: 404, body: releaseJSON()) }),
            ("403", { _ in UpdateHTTPResponse(status: 403, body: releaseJSON()) }),
            ("429", { _ in UpdateHTTPResponse(status: 429, body: releaseJSON()) }),
            ("500", { _ in UpdateHTTPResponse(status: 500, body: releaseJSON()) }),
            ("200 invalid json", { _ in UpdateHTTPResponse(status: 200, body: Data("nope".utf8)) }),
            ("204", { _ in UpdateHTTPResponse(status: 204, body: releaseJSON()) }),
        ]
        for (name, handler) in failures {
            let rig = Rig()
            rig.stub.handler = handler
            await rig.checker.checkIfDue()
            precondition(rig.stub.requests.count == 1, "\(name): one request")
            precondition(rig.checker.notice() == nil && rig.stored.version == nil, "\(name): no banner")
            precondition(rig.store.values["updateLastCheck"] as? Date == base, "\(name): lastCheck written")
            rig.clock.date = base.addingTimeInterval(3600)
            await rig.checker.checkIfDue()
            precondition(rig.stub.requests.count == 1, "\(name): no retry after 1 hour")
        }
    }

    @MainActor
    static func testSwitchOffWhileRequestRuns() async {
        let rig = Rig()
        let gate = Gate()
        rig.stub.handler = { _ in
            await gate.wait()
            return UpdateHTTPResponse(status: 200, body: releaseJSON())
        }
        let running = Task { @MainActor in await rig.checker.checkIfDue() }
        while rig.stub.requests.isEmpty { await Task.yield() }
        rig.store.set(false, forKey: "checkForUpdates")
        await gate.open()
        await running.value
        precondition(rig.stored.version == nil && rig.stored.url == nil, "result not stored after switch turned off")
        rig.store.set(true, forKey: "checkForUpdates")
        precondition(rig.checker.notice() == nil, "nothing shown after switch back on")
    }

    @MainActor
    static func testSameOrOlderVersionClearsStored() async {
        for tag in ["v1.0.0", "v0.9.0", "1.0.0"] {
            let rig = Rig(body: releaseJSON(tag: tag)) { $0.set("1.2.0", forKey: "updateLatestVersion"); $0.set(releaseURL, forKey: "updateLatestURL") }
            await rig.checker.checkIfDue()
            precondition(rig.stored.version == nil && rig.stored.url == nil, "\(tag): stored keys removed")
            precondition(rig.checker.notice() == nil, "\(tag): no banner")
        }
        let newer = Rig(current: "1.9.9", body: releaseJSON(tag: "v1.10.0"))
        await newer.checker.checkIfDue()
        precondition(newer.checker.notice()?.version == "1.10.0", "1.10.0 is newer than 1.9.9")
        let huge = Rig(body: releaseJSON(tag: "v99999999999999999999.0.0"))
        await huge.checker.checkIfDue()
        precondition(huge.checker.notice()?.version == "99999999999999999999.0.0", "20 digit major is newer")
        let zeros = Rig(current: "1.2.3", body: releaseJSON(tag: "v01.002.003"))
        await zeros.checker.checkIfDue()
        precondition(zeros.checker.notice() == nil, "leading zeros equal current")
    }

    @MainActor
    static func testInvalidResponseKeepsStored() async {
        let rig = Rig(body: Data("garbage".utf8)) { $0.set("1.2.0", forKey: "updateLatestVersion"); $0.set(releaseURL, forKey: "updateLatestURL") }
        await rig.checker.checkIfDue()
        precondition(rig.stored.version == "1.2.0" && rig.stored.url == releaseURL, "invalid response keeps stored info")
        precondition(rig.checker.notice()?.version == "1.2.0", "banner still shown")
    }

    @MainActor
    static func testBannerConditions() {
        func notice(current: String? = "1.0.0", _ values: [String: Any]) -> UpdateNotice? {
            let rig = Rig(current: current) { store in values.forEach { store.set($0.value, forKey: $0.key) } }
            return rig.checker.notice()
        }
        let good: [String: Any] = ["updateLatestVersion": "1.2.0", "updateLatestURL": releaseURL]
        precondition(notice(good)?.version == "1.2.0", "stored newer shows")
        precondition(notice([:]) == nil, "nothing stored")
        precondition(notice(["updateLatestURL": releaseURL]) == nil, "version missing")
        precondition(notice(["updateLatestVersion": "1.2.0"]) == nil, "url missing")
        precondition(notice(current: "1.2.0", good) == nil, "user already updated (equal)")
        precondition(notice(current: "2.0.0", good) == nil, "user already updated (older stored)")
        precondition(notice(["updateLatestVersion": "banana", "updateLatestURL": releaseURL]) == nil, "garbage version")
        precondition(notice(["updateLatestVersion": 5, "updateLatestURL": releaseURL]) == nil, "wrong typed version")
        precondition(notice(["updateLatestVersion": "1.2.0", "updateLatestURL": "https://evil.example/x"]) == nil, "bad url")
        precondition(notice(["updateLatestVersion": "1.2.0", "updateLatestURL": "https://github.com/stanleyoho/obliterator/releases/../../x"]) == nil, "dot dot url")
        precondition(notice(good.merging(["updateDismissedVersion": "1.2.0"]) { $1 }) == nil, "dismissed equal")
        precondition(notice(good.merging(["updateDismissedVersion": "1.5.0"]) { $1 }) == nil, "dismissed newer")
        precondition(notice(good.merging(["updateDismissedVersion": "1.1.0"]) { $1 })?.version == "1.2.0", "dismissed older still shows")
        precondition(notice(good.merging(["updateDismissedVersion": "junk"]) { $1 })?.version == "1.2.0", "junk dismissed ignored")
        precondition(notice(good.merging(["checkForUpdates": false]) { $1 }) == nil, "switch off")
        precondition(notice(good.merging(["checkForUpdates": "NO"]) { $1 }) == nil, "switch string NO")
        precondition(notice(current: "0.0.0", good) == nil, "current 0.0.0")
        precondition(notice(current: nil, good) == nil, "current nil")
    }

    @MainActor
    static func testSkipThisVersion() {
        let rig = Rig { $0.set("1.2.0", forKey: "updateLatestVersion"); $0.set(releaseURL, forKey: "updateLatestURL") }
        guard let shown = rig.checker.notice() else { preconditionFailure("banner expected") }
        precondition(rig.store.values["updateDismissedVersion"] == nil, "nothing dismissed before skip")
        rig.checker.skip(shown)
        precondition(rig.store.values["updateDismissedVersion"] as? String == "1.2.0", "dismissed version written")
        precondition(rig.checker.notice() == nil, "hidden after skip")
        rig.store.set("1.3.0", forKey: "updateLatestVersion")
        rig.store.set("https://github.com/stanleyoho/obliterator/releases/tag/v1.3.0", forKey: "updateLatestURL")
        precondition(rig.checker.notice()?.version == "1.3.0", "newer version shows again after skip")
    }
}

private final class Seen: @unchecked Sendable {
    var value: Date?
}

private actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
