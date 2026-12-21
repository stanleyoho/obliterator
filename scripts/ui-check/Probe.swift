import AppKit
@preconcurrency import ApplicationServices

func attr<T>(_ e: AXUIElement, _ key: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, key as CFString, &value) == .success else { return nil }
    return value as? T
}
func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) ?? [] }
func tree(_ e: AXUIElement) -> [AXUIElement] { [e] + children(e).flatMap(tree) }
func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) ?? "" }
func identifier(_ e: AXUIElement) -> String { attr(e, kAXIdentifierAttribute) ?? "" }
func label(_ e: AXUIElement) -> String { [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].compactMap { attr(e, $0) as String? }.first { !$0.isEmpty } ?? "" }
func box(_ e: AXUIElement) -> CGRect? {
    guard let p: AXValue = attr(e, kAXPositionAttribute), let s: AXValue = attr(e, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(p, .cgPoint, &point), AXValueGetValue(s, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}
func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}
func waitFor<T>(_ name: String, _ action: () -> T?) -> T {
    let deadline = Date().addingTimeInterval(Double(ProcessInfo.processInfo.environment["UI_CHECK_TIMEOUT"] ?? "20") ?? 20)
    while Date() < deadline {
        if let value = action() { return value }
        Thread.sleep(forTimeInterval: 0.25)
    }
    fail("畫面未就緒 \(CommandLine.arguments.dropFirst(3).joined(separator: " ")) \(name)")
}
func select(_ root: AXUIElement, _ id: String) {
    guard ["category-history", "category-line"].contains(id) else { fail("Unapproved category") }
    let row = waitFor(id) {
        tree(root).first { role($0) == kAXRowRole && tree($0).contains { identifier($0) == id } }
    }
    guard let parent: AXUIElement = attr(row, kAXParentAttribute),
          AXUIElementSetAttributeValue(parent, kAXSelectedRowsAttribute as CFString, [row] as CFArray) == .success else { fail("Cannot select category") }
}
struct Issue: Encodable {
    let rule: String
    let selector: String
    let text: String
    let value: String
    let new = true
}

func minimumFont(_ element: AXUIElement) -> Double? {
    let length = min(500, label(element).utf16.count)
    guard length > 0 else { return nil }
    var range = CFRange(location: 0, length: length)
    guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
    var value: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(element, kAXAttributedStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success,
          let string = value as? NSAttributedString else { return nil }
    var sizes: [Double] = []
    string.enumerateAttribute(NSAttributedString.Key(kAXFontTextAttribute.takeUnretainedValue() as String), in: NSRange(location: 0, length: string.length)) { font, _, _ in
        if let dictionary = font as? [String: Any], let size = dictionary[kAXFontSizeKey.takeUnretainedValue() as String] as? Double {
            sizes.append(size)
        }
    }
    return sizes.min()
}

func measure(_ root: AXUIElement, _ scope: AXUIElement, _ privacy: Bool) -> ([Issue], [Issue], [String: Int]) {
    let bounds = box(scope)!
    let exceptions = [NSFont.TextStyle.caption1, .caption2, .footnote].map { Double(NSFont.preferredFont(forTextStyle: $0, options: [:]).pointSize) }
    var violations: [Issue] = []
    var candidates: [Issue] = []
    var counts = ["font-size": 0, "page-overflow": 0, "covered": 0, "misaligned": 0]
    func record(_ rule: String, _ e: AXUIElement, _ path: String, _ value: String) {
        counts[rule, default: 0] += 1
        guard !privacy else { return }
        let id = identifier(e)
        let issue = Issue(rule: rule, selector: path + (id.isEmpty ? "" : "#\(id)"), text: String(label(e).prefix(20)), value: value)
        if ["font-size", "page-overflow"].contains(rule) { violations.append(issue) }
        else { candidates.append(issue) }
    }
    func visible(_ frame: CGRect, _ scroll: CGRect?) -> Bool {
        frame.width > 0 && frame.height > 0 && frame.intersects(bounds) && (scroll?.intersects(frame) ?? true)
    }
    func visit(_ e: AXUIElement, path: String, scroll: CGRect?) {
        if let frame = box(e), visible(frame, scroll), !path.isEmpty {
            if scroll == nil {
                let edges = [("left", frame.minX, bounds.minX, "<"), ("right", frame.maxX, bounds.maxX, ">"),
                             ("top", frame.minY, bounds.minY, "<"), ("bottom", frame.maxY, bounds.maxY, ">")]
                if let edge = edges.first(where: { $0.3 == "<" ? $0.1 < $0.2 - 1 : $0.1 > $0.2 + 1 }) {
                    record("page-overflow", e, path, "\(edge.0) \(String(format: "%.1f", edge.1)) \(edge.3) \(String(format: "%.1f", edge.2))")
                }
            }
            if role(e) == kAXStaticTextRole, let points = minimumFont(e), points < 12,
               !exceptions.contains(where: { abs($0 - points) <= 0.01 }) {
                record("font-size", e, path, String(format: points.rounded() == points ? "%.0fpt" : "%.1fpt", points))
            }
            if [kAXButtonRole, kAXCheckBoxRole, kAXTextFieldRole, kAXRowRole].contains(role(e)),
               bounds.contains(CGPoint(x: frame.midX, y: frame.midY)), scroll == nil {
                var hit: AXUIElement?
                if AXUIElementCopyElementAtPosition(root, Float(frame.midX), Float(frame.midY), &hit) == .success,
                   let hit, !tree(e).contains(where: { CFEqual($0, hit) }),
                   !tree(hit).contains(where: { CFEqual($0, e) }), role(hit) != kAXGroupRole {
                    record("covered", e, path, "hit=\(role(hit))")
                }
            }
        }
        let nearest = role(e) == kAXScrollAreaRole ? box(e) ?? scroll : scroll
        var ordinal: [String: Int] = [:]
        let siblings = children(e).map { child -> (AXUIElement, String) in
            let kind = role(child)
            let position = ordinal[kind, default: 0]
            ordinal[kind] = position + 1
            return (child, (path.isEmpty ? "" : path + "/") + "\(kind)[\(position)]")
        }
        for (index, a) in siblings.enumerated() {
            if let x = box(a.0), visible(x, nearest) {
                for b in siblings.dropFirst(index + 1) {
                    guard let y = box(b.0), visible(y, nearest),
                          x.maxX <= y.minX || y.maxX <= x.minX,
                          min(x.maxY, y.maxY) > max(x.minY, y.minY),
                          abs(x.midY-y.midY) > 0.5 else { continue }
                    if let delta = [abs(x.minY-y.minY), abs(x.maxY-y.maxY)].first(where: { $0 >= 1 && $0 <= 3 }) {
                        record("misaligned", a.0, a.1, "\(delta)pt")
                    }
                }
            }
            visit(a.0, path: a.1, scroll: nearest)
        }
    }
    visit(scope, path: "", scroll: nil)
    return (violations, candidates, counts)
}

func stable(_ scope: AXUIElement) {
    var previous: [String]?
    let _: Bool = waitFor("stable") {
        let next = tree(scope).map { "\(role($0)) \(String(describing: box($0)))" }
        defer { previous = next }
        if next == previous { return true }
        Thread.sleep(forTimeInterval: 0.25)
        return nil
    }
}

func windowID(_ pid: pid_t, _ window: AXUIElement) -> Int {
    let target = box(window)!
    let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    let windows = info.filter { $0[kCGWindowOwnerPID as String] as? Int == Int(pid) && $0[kCGWindowLayer as String] as? Int == 0 }
    func distance(_ item: [String: Any]) -> CGFloat {
        guard let bounds = item[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return .infinity }
        return abs(rect.width-target.width)+abs(rect.height-target.height)+abs(rect.minX-target.minX)+abs(rect.minY-target.minY)
    }
    guard let number = windows.min(by: { distance($0) < distance($1) })?[kCGWindowNumber as String] as? Int else { fail("No capture window") }
    return number
}

struct Result: Encodable {
    let route: String
    let locale: String
    let viewport: String
    let actual: String
    let screenshot: String?
    let violations: [Issue]
    let candidates: [Issue]
    let counts: [String: Int]?
    enum CodingKeys: String, CodingKey { case route, locale, viewport, actual, screenshot, violations, candidates, counts }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(route, forKey: .route)
        try container.encode(locale, forKey: .locale)
        try container.encode(viewport, forKey: .viewport)
        try container.encode(actual, forKey: .actual)
        try container.encode(screenshot, forKey: .screenshot)
        try container.encode(violations, forKey: .violations)
        try container.encode(candidates, forKey: .candidates)
        try container.encodeIfPresent(counts, forKey: .counts)
    }
}

let args = CommandLine.arguments
if args[1] == "permissions" {
    guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else { fail("需要輔助使用與螢幕錄製權限", 3) }
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    if CGDisplayIsAsleep(CGMainDisplayID()) != 0 || session["CGSSessionScreenIsLocked"] as? Bool == true || session[kCGSessionOnConsoleKey as String] as? Bool != true { fail("螢幕已鎖定", 3) }
    exit(0)
}
let pid = pid_t(args[2])!
let root = AXUIElementCreateApplication(pid)
let running = waitFor("registration") { NSRunningApplication(processIdentifier: pid) }
let window: AXUIElement = waitFor("window") {
    attr(root, kAXFocusedWindowAttribute) ?? (attr(root, kAXWindowsAttribute) as [AXUIElement]?)?.first
}
@MainActor func find(_ id: String) -> AXUIElement? { tree(window).first { identifier($0) == id } }
func press(_ element: AXUIElement) {
    guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else { fail("畫面未就緒 \(args.dropFirst(3).joined(separator: " "))") }
}
switch args[1] {
case "resize":
    running.activate()
    let dimensions = args[3].split(separator: "x").compactMap { Double($0) }
    var position = CGPoint(x: 20, y: 40)
    var size = CGSize(width: dimensions[0], height: dimensions[1])
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &position)!)
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
case "press":
    press(waitFor(args[3]) { find(args[3]) })
case "select":
    select(root, args[3])
case "cancel":
    press(waitFor("Back") { tree(window).first { role($0) == kAXButtonRole && label($0) == "Back" } })
    let _: Bool = waitFor("sheet dismissed") { tree(window).contains { role($0) == kAXSheetRole } ? nil : true }
case "settings":
    running.activate()
    press(waitFor("Settings menu") { tree(root).first { role($0) == kAXMenuItemRole && ["Settings…", "Settings...", "Settings"].contains(label($0)) } })
    let _: AXUIElement = waitFor("Settings window") { (attr(root, kAXWindowsAttribute) as [AXUIElement]?)?.first { (box($0)?.width ?? 0) == 440 } }
case "window":
    print(windowID(pid, window))
case "snapshot":
    stable(window)
    let frame = box(window)!
    let snapshot = "\(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))\n\(windowID(pid, window))"
    try snapshot.write(toFile: args[3], atomically: true, encoding: .utf8)
case "quit":
    guard running.terminate() else { fail("Cannot quit") }
case "measure":
    let route = args[3], locale = args[4], viewport = args[5]
    let scope: AXUIElement = waitFor("route") {
        switch route {
        case "home": return find("start-scan") == nil ? nil : window
        case "scan":
            let selected = ["pick-sample-footage.mov", "pick-sample-installer.dmg"].allSatisfy {
                guard let element = find($0) else { return false }
                return (attr(element, kAXValueAttribute) as NSNumber?)?.intValue == 1
            }
            return selected && find("pending-count") != nil ? window : nil
        case "confirm": return tree(window).first { role($0) == kAXSheetRole && tree($0).contains { identifier($0) == "confirm-trash" } }
        case "history", "line":
            let id = "category-" + route
            let row = tree(window).first { role($0) == kAXRowRole && tree($0).contains { identifier($0) == id } }
            return row.flatMap { (attr($0, kAXSelectedAttribute) as NSNumber?)?.boolValue == true ? window : nil }
        case "settings": return (attr(root, kAXWindowsAttribute) as [AXUIElement]?)?.first { box($0)?.width == 440 }
        case "fixture": return find(args[8]) != nil ? window : nil
        default: return nil
        }
    }
    stable(scope)
    let (violations, candidates, counts) = measure(root, scope, route == "line")
    let actual: String
    let captureID: Int?
    if route == "confirm" {
        let snapshot = try String(contentsOfFile: args[8], encoding: .utf8).split(separator: "\n")
        actual = String(snapshot[0])
        captureID = Int(snapshot[1])
    } else {
        let measuredWindow = route == "settings" ? scope : window
        let frame = box(measuredWindow)!
        actual = "\(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))"
        captureID = route == "line" || route == "fixture" ? nil : windowID(pid, measuredWindow)
    }
    let screenshot: String? = route == "line" || route == "fixture" ? nil : "ui-check/\(route)-\(locale)-\(viewport).png"
    if let screenshot {
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(captureID!), args[7] + "/" + screenshot]
        try capture.run()
        capture.waitUntilExit()
        guard capture.terminationStatus == 0 else { fail("capture failed") }
    }
    let result = Result(route: route, locale: locale, viewport: viewport, actual: actual, screenshot: screenshot, violations: violations, candidates: candidates, counts: route == "line" ? counts : nil)
    try JSONEncoder().encode(result).write(to: URL(fileURLWithPath: args[6]))
default: fail("Unknown action")
}
