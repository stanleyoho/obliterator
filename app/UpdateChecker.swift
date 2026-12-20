import Foundation

protocol UpdateStore: AnyObject {
    func object(forKey defaultName: String) -> Any?
    func bool(forKey defaultName: String) -> Bool
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
}

extension UserDefaults: UpdateStore {}

struct UpdateHTTPResponse: Sendable {
    let status: Int
    let body: Data
}

protocol UpdateHTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> UpdateHTTPResponse
}

struct URLSessionUpdateClient: UpdateHTTPClient {
    func send(_ request: URLRequest) async throws -> UpdateHTTPResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > UpdateChecker.maxBodyBytes { break }
        }
        return UpdateHTTPResponse(status: http.statusCode, body: data)
    }
}

struct UpdateVersion: Comparable, Equatable {
    let parts: [String]

    init?(_ text: String?) {
        guard let text else { return nil }
        var scalars = Substring(text)
        if scalars.hasPrefix("v") { scalars = scalars.dropFirst() }
        let pieces = scalars.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3 else { return nil }
        var cleaned: [String] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else { return nil }
            let trimmed = piece.drop(while: { $0 == "0" })
            cleaned.append(trimmed.isEmpty ? "0" : String(trimmed))
        }
        parts = cleaned
    }

    var text: String { parts.joined(separator: ".") }
    var isZero: Bool { parts.allSatisfy { $0 == "0" } }

    static func < (lhs: UpdateVersion, rhs: UpdateVersion) -> Bool {
        for (left, right) in zip(lhs.parts, rhs.parts) where left != right {
            if left.count != right.count { return left.count < right.count }
            return left < right
        }
        return false
    }
}

struct UpdateNotice: Equatable {
    let version: String
    let url: URL
}

@MainActor
final class UpdateChecker {
    static let endpoint = "https://api.github.com/repos/stanleyoho/obliterator/releases/latest"
    static let releasePrefix = "https://github.com/stanleyoho/obliterator/releases/"
    nonisolated static let maxBodyBytes = 1_048_576
    static let interval: TimeInterval = 86_400
    static let enabledKey = "checkForUpdates"
    static let lastCheckKey = "updateLastCheck"
    static let latestVersionKey = "updateLatestVersion"
    static let latestURLKey = "updateLatestURL"
    static let dismissedKey = "updateDismissedVersion"

    private let store: UpdateStore
    private let client: UpdateHTTPClient
    private let currentVersion: String?
    private let now: @MainActor () -> Date
    private var inFlight = false

    init(store: UpdateStore, client: UpdateHTTPClient, currentVersion: String?, now: @escaping @MainActor () -> Date = { Date() }) {
        self.store = store
        self.client = client
        self.currentVersion = currentVersion
        self.now = now
    }

    static func live(store: UpdateStore, currentVersion: String?) -> UpdateChecker {
        UpdateChecker(store: store, client: URLSessionUpdateClient(), currentVersion: currentVersion)
    }

    static func isEnabled(_ store: UpdateStore) -> Bool {
        store.object(forKey: enabledKey) == nil ? true : store.bool(forKey: enabledKey)
    }

    var isEnabled: Bool { Self.isEnabled(store) }

    func checkIfDue() async {
        guard isEnabled, let current = UpdateVersion(currentVersion), !current.isZero, let currentVersion else { return }
        guard !inFlight else { return }
        let moment = now()
        if let last = store.object(forKey: Self.lastCheckKey) as? Date, last <= moment,
           moment.timeIntervalSince(last) < Self.interval {
            return
        }
        inFlight = true
        defer { inFlight = false }
        store.set(moment, forKey: Self.lastCheckKey)

        var request = URLRequest(url: URL(string: Self.endpoint)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Obliterator/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        guard let response = try? await client.send(request) else { return }
        guard isEnabled else { return }
        record(response, current: current)
    }

    private func record(_ response: UpdateHTTPResponse, current: UpdateVersion) {
        guard response.status == 200, response.body.count <= Self.maxBodyBytes,
              let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let tag = object["tag_name"] as? String, let link = object["html_url"] as? String,
              let flags = Self.flags(object), let latest = UpdateVersion(tag),
              Self.validatedReleaseURL(link) != nil else { return }
        if flags.draft || flags.prerelease { return }
        if latest > current {
            store.set(latest.text, forKey: Self.latestVersionKey)
            store.set(link, forKey: Self.latestURLKey)
        } else {
            store.removeObject(forKey: Self.latestVersionKey)
            store.removeObject(forKey: Self.latestURLKey)
        }
    }

    private static func flags(_ object: [String: Any]) -> (draft: Bool, prerelease: Bool)? {
        var result = [false, false]
        for (index, key) in ["draft", "prerelease"].enumerated() {
            guard let value = object[key] else { continue }
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            result[index] = number.boolValue
        }
        return (result[0], result[1])
    }

    static func validatedReleaseURL(_ text: String) -> URL? {
        guard text.hasPrefix(releasePrefix), !text.contains("\\"), let url = URL(string: text),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == "github.com" else { return nil }
        let encoded = components.percentEncodedPath
        if (encoded.removingPercentEncoding ?? "").contains("\\") { return nil }
        for segment in encoded.split(separator: "/", omittingEmptySubsequences: false) {
            let raw = String(segment)
            let decoded = raw.removingPercentEncoding ?? raw
            if raw == "." || raw == ".." || decoded == "." || decoded == ".." { return nil }
        }
        return url
    }

    func notice() -> UpdateNotice? {
        guard isEnabled, let current = UpdateVersion(currentVersion), !current.isZero,
              let latest = UpdateVersion(store.object(forKey: Self.latestVersionKey) as? String),
              latest > current,
              let link = store.object(forKey: Self.latestURLKey) as? String,
              let url = Self.validatedReleaseURL(link) else { return nil }
        if let dismissed = UpdateVersion(store.object(forKey: Self.dismissedKey) as? String), latest <= dismissed {
            return nil
        }
        return UpdateNotice(version: latest.text, url: url)
    }

    func skip(_ notice: UpdateNotice) {
        store.set(notice.version, forKey: Self.dismissedKey)
    }
}
