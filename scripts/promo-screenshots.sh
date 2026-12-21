#!/bin/bash
set -euo pipefail
umask 077

if [[ $# -ne 1 || -z "$1" ]]; then
    printf 'Usage: %s <output directory>\n' "${0##*/}" >&2
    exit 2
fi
project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
app="${OBLITERATOR_APP:-$project/dist/Obliterator.app}"
app="${app%/}"
if [[ "$app" != *.app || ! -d "$app" || ! -x "$app/Contents/MacOS/FileCleaner" ]]; then
    printf 'Invalid or missing Obliterator app bundle: %s\n' "$app" >&2
    exit 1
fi
app="$(cd -- "$app" && pwd -P)"
output="$1"
scratch="$(mktemp -d)"
lock="$(getconf DARWIN_USER_TEMP_DIR)obliterator-promo.lock"
owns_lock=0
pid=""
stage=""
installed=()
target="setup"

stop_app() {
    if [[ -n "$pid" ]]; then
        if kill -0 "$pid" 2>/dev/null; then
            if ! kill "$pid"; then
                printf 'Warning: could not terminate screenshot app (PID %s)\n' "$pid" >&2
                return 1
            fi
            for ((attempt=0; attempt<25; attempt++)); do
                if ! kill -0 "$pid" 2>/dev/null; then break; fi
                sleep 0.2
            done
            if kill -0 "$pid" 2>/dev/null && ! kill -KILL "$pid"; then
                printf 'Warning: could not stop screenshot app (PID %s)\n' "$pid" >&2
                return 1
            fi
        fi
        wait "$pid" 2>/dev/null || true
        pid=""
    fi
}

cleanup() {
    local result=$?
    stop_app || result=1
    rm -rf -- "$scratch"
    if [[ -n "$stage" ]]; then
        if [[ "$result" != 0 && "${#installed[@]}" -gt 0 ]]; then
            for name in "${installed[@]}"; do
                if [[ -e "$stage/previous/$name.png" || -L "$stage/previous/$name.png" ]]; then
                    mv -f -- "$stage/previous/$name.png" "$output/$name.png" ||
                        printf 'Warning: could not restore %s.png
' "$name" >&2
                else
                    rm -f -- "$output/$name.png"
                fi
            done
        fi
        rm -rf -- "$stage"
    fi
    if [[ "$owns_lock" == 1 ]]; then rmdir -- "$lock"; fi
    if [[ "$result" != 0 ]]; then printf 'Screenshot run failed at %s\n' "$target" >&2; fi
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if ! mkdir -- "$lock" 2>/dev/null; then
    printf 'Another screenshot run holds the Obliterator capture lock: %s\n' "$lock" >&2
    exit 1
fi
owns_lock=1
check_app_is_closed() {
    local result=0
    pgrep -x FileCleaner >/dev/null || result=$?
    if [[ "$result" == 0 ]]; then
        printf 'Obliterator (FileCleaner) is already running. Close it before capturing.\n' >&2
        exit 1
    elif [[ "$result" != 1 ]]; then
        printf 'Could not check whether Obliterator (FileCleaner) is running.\n' >&2
        exit 1
    fi
}
check_app_is_closed

cat > "$scratch/capture.swift" <<'SWIFT'
import AppKit
import ApplicationServices
import CoreText
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else {
        return nil
    }
    return result as? T
}

func descendants(_ element: AXUIElement) -> [AXUIElement] {
    let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) ?? []
    return [element] + children.flatMap(descendants)
}

func origin(_ element: AXUIElement) -> CGPoint? {
    guard let value: AXValue = attribute(element, kAXPositionAttribute) else { return nil }
    var point = CGPoint.zero
    return AXValueGetValue(value, .cgPoint, &point) ? point : nil
}

func dimensions(_ element: AXUIElement) -> CGSize? {
    guard let value: AXValue = attribute(element, kAXSizeAttribute) else { return nil }
    var size = CGSize.zero
    return AXValueGetValue(value, .cgSize, &size) ? size : nil
}

func find(_ root: AXUIElement, _ identifier: String) -> AXUIElement? {
    descendants(root).first { attribute($0, kAXIdentifierAttribute) == identifier }
}

func waitFor<T>(_ label: String, _ action: () -> T?) -> T {
    let deadline = Date().addingTimeInterval(20)
    repeat {
        if let value = action() { return value }
        Thread.sleep(forTimeInterval: 0.25)
    } while Date() < deadline
    fail("Timed out waiting for \(label)")
}

func lineScrollArea(in elements: [AXUIElement]) -> AXUIElement? {
    elements.filter { attribute($0, kAXRoleAttribute) as String? == kAXScrollAreaRole }
        .max { (dimensions($0)?.width ?? 0) < (dimensions($1)?.width ?? 0) }
}

func toolbarBottom(in elements: [AXUIElement]) -> CGFloat? {
    elements.compactMap { element -> CGFloat? in
        guard attribute(element, kAXRoleAttribute) as String? == kAXToolbarRole,
              let point = origin(element), let size = dimensions(element), size.height > 0
        else { return nil }
        return point.y + size.height
    }.max()
}

func restartHeading(in elements: [AXUIElement]) -> AXUIElement? {
    elements.first {
        let role: String? = attribute($0, kAXRoleAttribute)
        let text: String? = attribute($0, kAXValueAttribute)
        return role == kAXStaticTextRole && (text == "Restart LINE" || text == "重新啟動 LINE")
    }
}

func sampleBackground(_ image: CGImage, _ context: CGContext, at point: CGPoint) -> [CGFloat] {
    let sample = CGRect(x: point.x, y: point.y, width: 1, height: 1)
    var pixel = [UInt8](repeating: 0, count: 4)
    if let patch = image.cropping(to: sample),
       let swatch = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
                              bytesPerRow: 4, space: context.colorSpace!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        swatch.draw(patch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return pixel.prefix(3).map { CGFloat($0) / 255 }
}

func redact(_ source: String, _ destination: String, _ pid: pid_t, _ window: Int, _ home: String,
            toolbarSource: String?) {
    let input = URL(fileURLWithPath: source)
    guard let imageSource = CGImageSourceCreateWithURL(input as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
          let context = CGContext(data: nil, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fail("Could not read capture") }
    guard image.width >= 1600 else { fail("Capture is narrower than 1600 px") }
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    context.draw(image, in: bounds)

    let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window))
        as? [[String: Any]] ?? []
    guard let info = windows.first(where: { $0[kCGWindowNumber as String] as? Int == window }),
          let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
    else { fail("Could not locate captured window for redaction") }

    // The panes display absolute paths in AX static text captions. Work in window
    // coordinates and paint over the complete caption, including truncated text.
    let scaleX = CGFloat(image.width) / frame.width
    let scaleY = CGFloat(image.height) / frame.height
    guard scaleX.isFinite, scaleY.isFinite, abs(scaleX - scaleY) < 0.02 else {
        fail("Window and capture coordinates differ")
    }
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 1)
    let elements = descendants(root)
    let sheet = elements.first { attribute($0, kAXRoleAttribute) as String? == kAXSheetRole }
    func pixelRect(_ screenRect: CGRect) -> CGRect {
        CGRect(x: (screenRect.minX - frame.minX) * scaleX,
               y: (frame.maxY - screenRect.maxY) * scaleY,
               width: screenRect.width * scaleX, height: screenRect.height * scaleY)
    }
    let sheetBox: CGRect? = sheet.flatMap { item in
        guard let point = origin(item), let size = dimensions(item) else { return nil }
        return pixelRect(CGRect(origin: point, size: size))
    }
    var boxes: [CGRect] = []
    for element in elements {
        let role: String? = attribute(element, kAXRoleAttribute)
        let candidates: [String] = [kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute]
            .compactMap { attribute(element, $0) }
        guard let value = candidates.first(where: { $0.hasPrefix("/") || $0.contains(home) }),
              let point = origin(element), let size = dimensions(element) else { continue }
        let local: CGRect
        if role == kAXButtonRole && value.contains(home + "/Downloads") {
            // SwiftUI exposes each scan row as a single button. Its second line
            // starts after the file icon and ends before the size column.
            local = CGRect(x: point.x + 20, y: point.y + size.height / 2,
                           width: size.width - 78, height: size.height / 2)
        } else if role == kAXStaticTextRole || role == kAXTextFieldRole {
            local = CGRect(origin: point, size: size)
        } else {
            continue
        }
        let box = pixelRect(local).insetBy(dx: -3, dy: -2).integral.intersection(bounds)
        guard !box.isEmpty, !boxes.contains(box) else { continue }
        context.saveGState()
        if role == kAXButtonRole, let sheetBox {
            // Preserve the confirmation sheet above the dimmed scan list.
            context.addRect(bounds)
            context.addRect(sheetBox)
            context.clip(using: .evenOdd)
        }
        // Match the caption background and display only the fixture-relative name.
        let sample = CGPoint(x: box.minX, y: bounds.height - box.maxY)
        let background = sampleBackground(image, context, at: sample)
        context.setFillColor(red: background[0], green: background[1], blue: background[2], alpha: 1)
        context.fill(box)
        let relative = value.components(separatedBy: home + "/").last?
            .components(separatedBy: ", ").first ?? ""
        let relativePath = role == kAXButtonRole
            ? String(relative.prefix { !$0.isWhitespace && $0 != "、" && $0 != "，" && $0 != "・" })
            : relative
        if value.contains(home + "/") && !relativePath.isEmpty {
            let ink = CGColor(gray: background[0] < 0.5 ? 0.68 : 0.36, alpha: 1)
            let label = NSAttributedString(string: relativePath, attributes: [
                .font: NSFont.systemFont(ofSize: 10 * scaleY),
                .foregroundColor: NSColor(cgColor: ink)!
            ])
            context.saveGState()
            context.clip(to: box)
            context.textPosition = CGPoint(x: box.minX + 4, y: box.midY - 3 * scaleY)
            CTLineDraw(CTLineCreateWithAttributedString(label), context)
            context.restoreGState()
        }
        context.restoreGState()
        boxes.append(box)
    }
    guard !boxes.isEmpty else { fail("No visible path captions found for redaction") }
    print("Path captions redacted: \(boxes.count)")
    if let toolbarSource {
        guard let area = lineScrollArea(in: elements), let areaOrigin = origin(area),
              let toolbarEdge = toolbarBottom(in: elements),
              let restart = restartHeading(in: elements), let heading = origin(restart),
              toolbarEdge > frame.minY, heading.y >= toolbarEdge, heading.y < frame.maxY else {
            fail("Cannot isolate the LINE health card")
        }
        // SwiftUI scrolls behind a translucent toolbar. Use the same window's
        // original toolbar pixels, captured before opening the health pane.
        let toolbarURL = URL(fileURLWithPath: toolbarSource)
        let toolbarHeight = ceil((toolbarEdge - frame.minY) * scaleY)
        guard let toolbarImageSource = CGImageSourceCreateWithURL(toolbarURL as CFURL, nil),
              let toolbarImage = CGImageSourceCreateImageAtIndex(toolbarImageSource, 0, nil),
              toolbarImage.width == image.width, toolbarImage.height == image.height,
              let toolbar = toolbarImage.cropping(to: CGRect(x: 0, y: 0, width: bounds.width,
                                                            height: toolbarHeight))
        else { fail("Cannot preserve the original LINE toolbar") }
        let toolbarRect = CGRect(x: 0, y: bounds.height - toolbarHeight, width: bounds.width,
                                 height: toolbarHeight)
        context.draw(toolbar, in: toolbarRect)

        // Hide any remainder above the restart card and below the native toolbar.
        // LineView pads each card by 14pt and separates consecutive cards by 18pt.
        let cardTop = heading.y - 14
        let contentTop = max(toolbarEdge, areaOrigin.y)
        let blank = max(0, cardTop - contentTop)
        guard blank / frame.height <= 0.15 else { fail("Too much blank space above LINE sections") }
        if blank > 0 {
            let screenMask = CGRect(x: areaOrigin.x, y: contentTop,
                                    width: frame.maxX - areaOrigin.x, height: blank)
            let mask = pixelRect(screenMask).integral.intersection(bounds)
            let sample = CGPoint(x: mask.minX + 4, y: bounds.height - mask.minY)
            let background = sampleBackground(image, context, at: sample)
            context.setFillColor(red: background[0], green: background[1], blue: background[2], alpha: 1)
            context.fill(mask)
        }
        print(String(format: "LINE blank below toolbar: %.1f%%", 100 * blank / frame.height))
    }
    let output = URL(fileURLWithPath: destination)
    guard let normalized = context.makeImage(),
          let writer = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fail("Could not write PNG") }
    CGImageDestinationAddImage(writer, normalized, nil)
    guard CGImageDestinationFinalize(writer) else { fail("Could not finalize PNG") }
}

let args = CommandLine.arguments
switch args[1] {
case "permissions":
    guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
        fail("Accessibility and Screen Recording permissions are required")
    }
case "redact":
    let toolbarSource = args[7] == "line" ? args[8] : nil
    redact(args[2], args[3], pid_t(args[4])!, Int(args[5])!, args[6], toolbarSource: toolbarSource)
default:
    let pid = pid_t(args[2])!
    let running = waitFor("AppKit registration") { NSRunningApplication(processIdentifier: pid) }
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 1)
    switch args[1] {
    case "window":
        let number: Int = waitFor("Obliterator window") {
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                as? [[String: Any]] ?? []
            let owned = windows.filter {
                $0[kCGWindowOwnerPID as String] as? Int == Int(pid) &&
                $0[kCGWindowLayer as String] as? Int == 0
            }
            func area(_ info: [String: Any]) -> CGFloat {
                guard let data = info[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: data as CFDictionary) else { return 0 }
                return rect.width * rect.height
            }
            // A confirmation sheet can be listed ahead of the full window.
            return owned.max(by: { area($0) < area($1) })?[kCGWindowNumber as String] as? Int
        }
        print(number)
    case "resize":
        let window: AXUIElement = waitFor("main window") {
            let windows: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
            return windows.first
        }
        running.activate()
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        let display = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1160, height: 900)
        var position = CGPoint(x: 20, y: NSStatusBar.system.thickness + 5)
        if let value = AXValueCreate(.cgPoint, &position) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        }
        let requestedHeight: CGFloat = args[3] == "line" ? 610 : 1020
        var size = CGSize(width: min(1160, display.width - 20), height: min(requestedHeight, display.height - 10))
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        }
    case "select-line":
        let lineRow: AXUIElement = waitFor("LINE sidebar row") {
            let windows: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
            let elements = windows.flatMap(descendants)
            for row in elements where attribute(row, kAXRoleAttribute) as String? == kAXRowRole {
                if descendants(row).contains(where: { element in
                    let id: String? = attribute(element, kAXIdentifierAttribute)
                    let label: String? = attribute(element, kAXValueAttribute)
                    return id == "category-line" || label == "LINE"
                }) {
                    return row
                }
            }
            // A newly opened window can inherit a collapsed sidebar.
            if let show = elements.first(where: { element in
                let title: String = attribute(element, kAXDescriptionAttribute) ??
                    attribute(element, kAXTitleAttribute) ?? ""
                return title == "Show Sidebar" || title == "顯示側邊欄"
            }) {
                AXUIElementPerformAction(show, kAXPressAction as CFString)
            }
            return nil
        }
        guard let list: AXUIElement = attribute(lineRow, kAXParentAttribute) else {
            fail("Cannot locate LINE sidebar outline")
        }
        let selection = AXUIElementSetAttributeValue(list, kAXSelectedRowsAttribute as CFString,
                                                   [lineRow] as CFArray)
        if selection != .success {
            fail("Cannot select LINE sidebar row (AX \(selection.rawValue))")
        }
    case "scroll-line":
        let label = waitFor("synthetic LINE group folder") {
            descendants(root).first {
                let text: String = attribute($0, kAXValueAttribute) ?? ""
                return text.hasSuffix("demo.jp.naver.line.mac")
            }
        }
        let elements = descendants(root)
        guard let area = lineScrollArea(in: elements), let top = origin(area), let size = dimensions(area),
              let toolbarEdge = toolbarBottom(in: elements),
              let restart = restartHeading(in: elements), let heading = origin(restart),
              let row = origin(label) else { fail("Cannot locate LINE screenshot sections") }
        // Bring the restart card to the toolbar edge without clipping its heading.
        let scrollRoom = heading.y - max(top.y, toolbarEdge) - 15
        if scrollRoom > 0, row.y + 60 > top.y + size.height {
            guard let bar: AXUIElement = attribute(area, kAXVerticalScrollBarAttribute),
                  AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, 1 as CFNumber) == .success
            else { fail("Cannot scroll LINE settings") }
            let end: CGPoint = waitFor("LINE capacity scroll") {
                guard let newPoint = origin(label), newPoint.y < row.y else { return nil }
                return newPoint
            }
            let fraction = min(1, scrollRoom / (row.y - end.y))
            guard AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, Double(fraction) as CFNumber) == .success
            else { fail("Cannot keep the LINE restart section visible") }
        }
    case "wait-text":
        let label = args[3]
        let _: AXUIElement = waitFor(label) {
            descendants(root).first { attribute($0, kAXValueAttribute) as String? == label }
        }
    case "wait", "press":
        let identifier = args[3]
        let element = waitFor(identifier) { find(root, identifier) }
        if args[1] == "press" {
            guard identifier == "start-scan" || identifier == "review-selection" ||
                identifier.hasPrefix("pick-") else { fail("Control is not approved for capture") }
            guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
                fail("Cannot press \(identifier)")
            }
        }
    default:
        fail("Unknown capture helper action")
    }
}
SWIFT

helper="$scratch/capture"
/usr/bin/swiftc -module-cache-path "$scratch/module-cache" "$scratch/capture.swift" -o "$helper"
"$helper" permissions

fixture="$scratch/home"
downloads="$fixture/Downloads"
container="$fixture/Library/Containers/jp.naver.line.mac/Data/Library/Caches"
group="$fixture/Library/Group Containers/demo.jp.naver.line.mac"
mkdir -p -- "$downloads"/{Reference,Copies} "$container" "$group"
mkfile -n 320m "$downloads/sample-footage.mov"
mkfile -n 42m "$downloads/sample-installer.dmg"
touch -t 202001010000 "$downloads/sample-installer.dmg"
mkfile -n 27m "$downloads/sample-archive.zip"
dd if=/dev/zero of="$downloads/Reference/sample-reference.pdf" bs=1048576 count=6 2>/dev/null
cp -p -- "$downloads/Reference/sample-reference.pdf" "$downloads/Copies/sample-reference-copy.pdf"
mkfile -n 24m "$container/sample-cache.bin"
mkfile -n 8m "$group/sample-attachments.bin"

capture() {
    local window
    window="$("$helper" window "$pid")"
    /usr/sbin/screencapture -x -o -l "$window" "$scratch/raw.png"
    "$helper" redact "$scratch/raw.png" "$scratch/$target" "$pid" "$window" "$fixture" "${target%%-*}" "$scratch/line-toolbar.png"
}

launch() {
    check_app_is_closed
    env CFFIXED_USER_HOME="$fixture" HOME="$fixture" \
        "$app/Contents/MacOS/FileCleaner" --scan-root "$downloads" \
        -AppleLanguages "($preferences)" -AppleShowScrollBars Always -checkForUpdates NO >"$scratch/app.log" 2>&1 &
    pid=$!
    "$helper" resize "$pid" "${target%%-*}"
}

for language in en zh-TW; do
    target="scan-$language.png"
    preferences=en
    memory_label="Physical memory"
    if [[ "$language" == zh-TW ]]; then
        preferences=zh-Hant
        memory_label="實體記憶體"
    fi
    launch
    "$helper" press "$pid" start-scan
    "$helper" press "$pid" pick-sample-footage.mov
    "$helper" press "$pid" pick-sample-installer.dmg
    sleep 0.3
    capture

    target="move-confirm-$language.png"
    "$helper" press "$pid" review-selection
    "$helper" wait "$pid" confirm-trash
    sleep 0.3
    capture

    # Terminate at the confirmation sheet. The destructive button is never pressed.
    stop_app
    target="line-$language.png"
    launch
    "$helper" wait "$pid" start-scan
    line_window="$("$helper" window "$pid")"
    /usr/sbin/screencapture -x -o -l "$line_window" "$scratch/line-toolbar.png"
    "$helper" select-line "$pid"
    "$helper" wait "$pid" line-refresh
    "$helper" wait-text "$pid" "$memory_label"
    "$helper" scroll-line "$pid"
    sleep 0.25
    capture
    stop_app
done

target="publish"
mkdir -p -- "$output"
stage="$(mktemp -d "$output/.promo-stage.XXXXXX")"
mkdir -- "$stage/previous"
names=(scan-en scan-zh-TW move-confirm-en move-confirm-zh-TW line-en line-zh-TW)
for name in "${names[@]}"; do
    if [[ -d "$output/$name.png" ]]; then
        printf 'Cannot replace a directory with %s.png\n' "$name" >&2
        exit 1
    fi
    if [[ -e "$output/$name.png" || -L "$output/$name.png" ]]; then
        cp -pP -- "$output/$name.png" "$stage/previous/$name.png"
    fi
    cp -- "$scratch/$name.png" "$stage/$name.png"
done
for name in "${names[@]}"; do
    # Record the rollback before the move can take effect.
    installed+=("$name")
    mv -f -- "$stage/$name.png" "$output/$name.png"
done
