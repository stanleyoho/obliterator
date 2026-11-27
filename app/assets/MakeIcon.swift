import AppKit

guard (2...3).contains(CommandLine.arguments.count) else {
    fatalError("Usage: make-icon output.png [pixels]")
}
let pixels = CommandLine.arguments.count == 3 ? Int(CommandLine.arguments[2]) ?? 1024 : 1024
guard (16...1024).contains(pixels) else { fatalError("Icon size must be 16–1024 pixels") }

func shade(_ hex: UInt32) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func fill(_ context: CGContext, _ path: CGPath, _ color: CGColor) {
    context.addPath(path)
    context.setFillColor(color)
    context.fillPath()
}

func seam(_ context: CGContext, _ width: CGFloat, start: CGPoint,
          shape: (CGMutablePath) -> Void) {
    let path = CGMutablePath()
    path.move(to: start)
    shape(path)
    context.saveGState()
    context.setBlendMode(.clear)
    context.setLineWidth(width)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.addPath(path)
    context.strokePath()
    context.restoreGState()
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func drawMark(in context: CGContext) {
    let ink = shade(0xFFFFFF)
    context.saveGState()
    context.translateBy(x: 513, y: 510)
    context.rotate(by: -37 * .pi / 180)

    // A separate grip tone keeps the silhouette legible where it meets the fingers.
    fill(context, rounded(-182, -33, 508, 66, 31), ink)
    fill(context, rounded(290, -40, 52, 80, 22), ink)
    let head = CGMutablePath()
    head.addLines(between: [
        point(-290, -112), point(-267, -139), point(-106, -139), point(-79, -112),
        point(-79, 112), point(-106, 139), point(-267, 139), point(-290, 112)
    ])
    head.closeSubpath()
    fill(context, head, ink)
    seam(context, 13, start: point(-252, 98)) { $0.addLine(to: point(-117, 98)) }

    let fist = CGMutablePath()
    fist.move(to: point(131, -99))
    fist.addQuadCurve(to: point(176, -67), control: point(169, -85))
    fist.addQuadCurve(to: point(193, -30), control: point(192, -49))
    fist.addLine(to: point(197, 50))
    fist.addCurve(to: point(145, 75), control1: point(197, 82), control2: point(165, 88))
    fist.addCurve(to: point(91, 82), control1: point(128, 92), control2: point(107, 94))
    fist.addCurve(to: point(36, 78), control1: point(78, 96), control2: point(50, 96))
    fist.addCurve(to: point(-16, 46), control1: point(10, 91), control2: point(-17, 71))
    fist.addLine(to: point(-17, 18))
    fist.addCurve(to: point(-37, -47), control1: point(-46, 4), control2: point(-53, -27))
    fist.addLine(to: point(-11, -79))
    fist.addQuadCurve(to: point(5, -119), control: point(0, -95))
    fist.addLine(to: point(6, -173))
    fist.addQuadCurve(to: point(24, -196), control: point(6, -188))
    fist.addLine(to: point(104, -202))
    fist.addQuadCurve(to: point(128, -181), control: point(124, -202))
    fist.addLine(to: point(129, -122))
    fist.addQuadCurve(to: point(131, -99), control: point(127, -105))
    fist.closeSubpath()
    fill(context, fist, ink)

    for (x, y): (CGFloat, CGFloat) in [(39, 72), (94, 76), (146, 71)] {
        seam(context, 12, start: point(x, y)) { path in
            path.addQuadCurve(to: point(x + 4, 39), control: point(x + 5, y - 19))
        }
    }
    seam(context, 14, start: point(-28, -9)) { path in
        path.addCurve(to: point(79, -34), control1: point(2, 19), control2: point(61, 3))
        path.addQuadCurve(to: point(44, -57), control: point(82, -52))
    }
    context.restoreGState()
}

let canvas = NSImage(size: NSSize(width: pixels, height: pixels), flipped: false) { _ in
    guard let context = NSGraphicsContext.current?.cgContext else { return false }
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    let tile = rounded(91, 91, 842, 842, 185)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -13), blur: 26,
                      color: CGColor(gray: 0.1, alpha: 0.18))
    fill(context, tile, shade(0xFAFAFF))
    context.restoreGState()

    context.saveGState()
    context.addPath(tile)
    context.clip()
    if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                 colors: [shade(0xFFFFFF), shade(0xF0F1FA)] as CFArray,
                                 locations: nil) {
        context.drawLinearGradient(gradient, start: point(420, 933), end: point(695, 91),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    context.restoreGState()
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    drawMark(in: context)
    if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                 colors: [shade(0x53BAF8), shade(0x6462F7), shade(0x4023B8)] as CFArray,
                                 locations: [0, 0.49, 1]) {
        context.setBlendMode(.sourceIn)
        context.drawLinearGradient(gradient, start: point(320, 805), end: point(766, 243),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    context.endTransparencyLayer()
    return true
}
guard let representation = canvas.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: representation),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("Could not encode the app icon")
}
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
