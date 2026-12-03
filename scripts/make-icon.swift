import AppKit

guard CommandLine.arguments.count == 2 else { fatalError("Pass an output .iconset directory") }
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let components = [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255,
                      CGFloat(hex & 255) / 255, alpha]
    return CGColor(colorSpace: space, components: components)!
}

func bitmap(_ size: Int) -> CGContext {
    CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}

func linear(_ context: CGContext, _ path: CGPath, _ from: CGPoint, _ to: CGPoint, _ stops: [(CGFloat, CGColor)]) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(gradient(stops), start: from, end: to,
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func glow(_ context: CGContext, at center: CGPoint, radius: CGFloat, color: Int, opacity: CGFloat) {
    let light = gradient([(0, rgb(color, opacity)), (1, rgb(color, 0))])
    context.drawRadialGradient(light, startCenter: center, startRadius: 0,
                               endCenter: center, endRadius: radius, options: [])
}

func roundedPlate(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func offset(_ path: CGPath, x: CGFloat = 0, y: CGFloat) -> CGPath {
    var transform = CGAffineTransform(translationX: x, y: y)
    return path.copy(using: &transform)!
}

func pulsePath() -> CGPath {
    let vertices: [CGPoint] = [
        .init(x: 174, y: 530), .init(x: 343, y: 530), .init(x: 445, y: 783),
        .init(x: 574, y: 401), .init(x: 648, y: 572), .init(x: 850, y: 572),
        .init(x: 850, y: 480), .init(x: 709, y: 480), .init(x: 567, y: 203),
        .init(x: 438, y: 552), .init(x: 397, y: 438), .init(x: 174, y: 438)
    ]
    func inset(_ vertex: CGPoint, toward end: CGPoint) -> CGPoint {
        let dx = end.x - vertex.x, dy = end.y - vertex.y
        let ratio = 8 / hypot(dx, dy)
        return CGPoint(x: vertex.x + dx * ratio, y: vertex.y + dy * ratio)
    }
    let path = CGMutablePath()
    for i in vertices.indices {
        let vertex = vertices[i]
        let before = inset(vertex, toward: vertices[(i + vertices.count - 1) % vertices.count])
        let after = inset(vertex, toward: vertices[(i + 1) % vertices.count])
        if i == 0 { path.move(to: before) } else { path.addLine(to: before) }
        path.addQuadCurve(to: after, control: vertex)
    }
    path.closeSubpath()
    return path
}

func drawPlate(_ context: CGContext, compact: Bool) {
    let rim = roundedPlate(CGRect(x: 70, y: 72, width: 884, height: 878), 199)
    let face = roundedPlate(CGRect(x: 82, y: 88, width: 860, height: 850), 188)
    let upperLeft = CGPoint(x: 188, y: 910), lowerRight = CGPoint(x: 828, y: 118)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -15), blur: 20, color: rgb(0x000000, 0.48))
    context.setFillColor(rgb(0x111819))
    context.addPath(rim)
    context.fillPath()
    context.restoreGState()
    linear(context, rim, upperLeft, lowerRight, [
        (0, rgb(0xabb7b0)), (0.18, rgb(0x576360)), (0.43, rgb(0x252f30)),
        (0.69, rgb(0x141b1d)), (0.88, rgb(0x4c5751)), (1, rgb(0x303a38))
    ])
    linear(context, face, upperLeft, lowerRight, [
        (0, rgb(0x475351)), (0.25, rgb(0x2d3939)), (0.60, rgb(0x1b2426)), (1, rgb(0x101719))
    ])
    context.saveGState()
    context.addPath(face)
    context.clip()
    glow(context, at: CGPoint(x: 220, y: 958), radius: 600, color: 0xe9f3ea, opacity: 0.15)
    glow(context, at: CGPoint(x: 702, y: 102), radius: 380, color: 0x7d916e, opacity: 0.11)

    // A broad reflected light source follows the curvature of the dark face.
    let reflection = CGMutablePath()
    reflection.move(to: CGPoint(x: 45, y: 659))
    reflection.addCurve(to: CGPoint(x: 1000, y: 784), control1: CGPoint(x: 338, y: 493), control2: CGPoint(x: 746, y: 602))
    reflection.addLine(to: CGPoint(x: 1000, y: 990))
    reflection.addLine(to: CGPoint(x: 45, y: 990))
    reflection.closeSubpath()
    for band in 0..<10 {
        linear(context, offset(reflection, y: CGFloat(band) * 3.6), CGPoint(x: 315, y: 900), CGPoint(x: 545, y: 556),
               [(0, rgb(0xf0f6ee, 0.003)), (0.80, rgb(0xe4f0e2, 0.009)), (1, rgb(0xe4f0e2, 0.012))])
    }
    if !compact {
        context.setLineWidth(0.55)
        context.setStrokeColor(rgb(0xdce9e4, 0.024))
        for y in stride(from: 90, to: 940, by: 4) {
            context.move(to: CGPoint(x: 80, y: y))
            context.addLine(to: CGPoint(x: 946, y: y))
        }
        context.strokePath()
    }
    context.restoreGState()
}

func bevel(_ context: CGContext, face: CGPath, shiftX: CGFloat, shiftY: CGFloat,
           from: CGPoint, to: CGPoint, stops: [(CGFloat, CGColor)]) {
    context.saveGState()
    context.addPath(face)
    context.clip()
    let exposedEdge = CGMutablePath()
    exposedEdge.addRect(canvas)
    exposedEdge.addPath(offset(face, x: shiftX, y: shiftY))
    context.addPath(exposedEdge)
    context.clip(using: .evenOdd)
    context.drawLinearGradient(gradient(stops), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func drawPulse(_ context: CGContext, compact: Bool) {
    let face = pulsePath()
    let depth = compact ? 12 : 18
    let foot = offset(face, y: -CGFloat(depth))
    context.saveGState()
    context.setShadow(offset: CGSize(width: 2, height: -11), blur: 13, color: rgb(0x020600, 0.86))
    context.setFillColor(rgb(0x405e25))
    context.addPath(foot)
    context.fillPath()
    context.restoreGState()
    // Stack the sidewall beneath the enamel so diagonal edges cast a continuous silhouette.
    for step in stride(from: depth, through: 1, by: -1) {
        let wall = offset(face, y: -CGFloat(step))
        linear(context, wall, CGPoint(x: 225, y: 690), CGPoint(x: 775, y: 310),
               [(0, rgb(0x91ab4b)), (0.48, rgb(0x6e8d34)), (1, rgb(0x4b612e))])
        context.setFillColor(rgb(0x111f0c, 0.43 * CGFloat(step) / CGFloat(depth)))
        context.addPath(wall)
        context.fillPath()
    }
    linear(context, face, CGPoint(x: 309, y: 754), CGPoint(x: 710, y: 257), [
        (0, rgb(0xeeffae)), (0.32, rgb(0xd3f880)), (0.56, rgb(0xb8eb5b)), (1, rgb(0x8ac745))
    ])
    context.saveGState()
    context.addPath(face)
    context.clip()
    glow(context, at: CGPoint(x: 408, y: 707), radius: 210, color: 0xffffce, opacity: 0.57)
    let enamel = gradient([(0, rgb(0xffffec, 0)), (0.32, rgb(0xffffec, 0.04)), (0.49, rgb(0xffffec, 0.22)),
                          (0.60, rgb(0xffffec, 0.06)), (1, rgb(0xffffec, 0))])
    context.drawLinearGradient(enamel, start: CGPoint(x: 280, y: 700), end: CGPoint(x: 535, y: 345), options: [])
    context.restoreGState()
    let from = CGPoint(x: 279, y: 758), to = CGPoint(x: 773, y: 315)
    bevel(context, face: face, shiftX: 3, shiftY: -6, from: from, to: to,
          stops: [(0, rgb(0xffffd6, 0.97)), (0.58, rgb(0xecffb9, 0.74)), (1, rgb(0xe1ff99, 0.46))])
    bevel(context, face: face, shiftX: -2, shiftY: 4, from: from, to: to,
          stops: [(0, rgb(0x85a542, 0.55)), (1, rgb(0x4b762d, 0.78))])
}

func master(compact: Bool) -> CGImage {
    let context = bitmap(1024)
    drawPlate(context, compact: compact)
    drawPulse(context, compact: compact)
    return context.makeImage()!
}

let full = master(compact: false), small = master(compact: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = bitmap(pixels)
        context.interpolationQuality = .high
        context.draw(pixels <= 32 ? small : full, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
        let png = rep.representation(using: .png, properties: [:])!
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x.png" : ".png")
        try png.write(to: output.appendingPathComponent(name), options: .atomic)
    }
}
