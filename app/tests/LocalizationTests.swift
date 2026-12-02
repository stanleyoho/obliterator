import Foundation

@main
enum LocalizationTests {
    static func main() throws {
        testLanguageCode()
        try testScanBody()
        try testMoveBody()
        try testRestoreBody()
    }

    static func testLanguageCode() {
        precondition(EngineLanguage.code(preferred: ["zh-Hant"]) == "zh-Hant")
        precondition(EngineLanguage.code(preferred: ["zh-Hant", "en"]) == "zh-Hant")
        precondition(EngineLanguage.code(preferred: ["en"]) == "en")
        precondition(EngineLanguage.code(preferred: ["zh-Hans"]) == "en")
        precondition(EngineLanguage.code(preferred: ["ja"]) == "en")
        precondition(EngineLanguage.code(preferred: []) == "en")
        // Only the first preferred localization decides.
        precondition(EngineLanguage.code(preferred: ["en", "zh-Hant"]) == "en")
    }

    static func decode(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            preconditionFailure("request body is not a JSON object")
        }
        return object
    }

    static func testScanBody() throws {
        for lang in ["en", "zh-Hant"] {
            let body = try decode(EngineRequest.scan(roots: ["/a", "/b"], lang: lang))
            precondition(body["lang"] as? String == lang)
            precondition(body["roots"] as? [String] == ["/a", "/b"])
            precondition(Set(body.keys) == ["roots", "lang"], "\(body.keys)")
        }
    }

    static func testMoveBody() throws {
        let snapshot = Data(#"{"files":{"/a":[1,2]},"version":3}"#.utf8)
        for lang in ["en", "zh-Hant"] {
            let body = try decode(EngineRequest.move(paths: ["/a"], snapshot: snapshot, lang: lang))
            precondition(body["lang"] as? String == lang)
            precondition(body["paths"] as? [String] == ["/a"])
            let echoed = try JSONSerialization.data(withJSONObject: body["snapshot"] as Any, options: [.sortedKeys])
            let original = try JSONSerialization.data(
                withJSONObject: JSONSerialization.jsonObject(with: snapshot), options: [.sortedKeys])
            precondition(echoed == original)
            precondition(Set(body.keys) == ["paths", "snapshot", "lang"], "\(body.keys)")
        }
    }

    static func testRestoreBody() throws {
        let receipt = Receipt(original: "/example/file", trash: "/trash/file", identity: [4, 5])
        for lang in ["en", "zh-Hant"] {
            let body = try decode(EngineRequest.restore(receipt: receipt, lang: lang))
            precondition(body["lang"] as? String == lang)
            precondition(Set(body.keys) == ["receipt", "lang"], "\(body.keys)")
            let echoed = try JSONDecoder().decode(
                Receipt.self, from: JSONSerialization.data(withJSONObject: body["receipt"] as Any))
            precondition(echoed == receipt)
        }
    }
}
