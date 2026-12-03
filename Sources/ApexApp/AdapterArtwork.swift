import SwiftUI

/// A perspective drawing of the two eight-contact rows of a diagnostic plug.
struct AdapterArtwork: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 300, size.height / 160)
            context.translateBy(x: (size.width - 300 * scale) / 2, y: (size.height - 160 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            draw(in: context)
        }
        .aspectRatio(300 / 160, contentMode: .fit)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func draw(in space: GraphicsContext) {
        let graphite = Color(red: 0.13, green: 0.16, blue: 0.18)
        let silver = Color(red: 0.67, green: 0.72, blue: 0.72)
        let brass = Color(red: 0.91, green: 0.79, blue: 0.49)
        func gradient(_ colors: [Color], _ start: CGPoint, _ end: CGPoint) -> GraphicsContext.Shading {
            .linearGradient(Gradient(colors: colors), startPoint: start, endPoint: end)
        }
        var cable = Path()
        cable.move(to: CGPoint(x: 176, y: 58))
        cable.addCurve(to: CGPoint(x: 314, y: 9), control1: CGPoint(x: 224, y: 9), control2: CGPoint(x: 268, y: 35))
        space.stroke(cable, with: .color(.black.opacity(0.82)), style: .init(lineWidth: 17, lineCap: .round))
        space.stroke(cable, with: gradient([graphite, .gray, graphite], CGPoint(x: 205, y: 10), CGPoint(x: 205, y: 43)),
                     style: .init(lineWidth: 12, lineCap: .round))
        var projected = space
        projected.translateBy(x: 1, y: 34)
        projected.concatenate(CGAffineTransform(a: 1, b: -0.115, c: 0.18, d: 0.94, tx: 0, ty: 0))
        var shell = Path()
        shell.move(to: CGPoint(x: 29, y: 36))
        shell.addLine(to: CGPoint(x: 170, y: 36))
        shell.addQuadCurve(to: CGPoint(x: 181, y: 49), control: CGPoint(x: 183, y: 36))
        shell.addLine(to: CGPoint(x: 169, y: 101))
        shell.addQuadCurve(to: CGPoint(x: 158, y: 111), control: CGPoint(x: 167, y: 111))
        shell.addLine(to: CGPoint(x: 42, y: 111))
        shell.addQuadCurve(to: CGPoint(x: 30, y: 101), control: CGPoint(x: 32, y: 111))
        shell.addLine(to: CGPoint(x: 18, y: 49))
        shell.addQuadCurve(to: CGPoint(x: 29, y: 36), control: CGPoint(x: 15, y: 36))
        shell.closeSubpath()
        let upper = CGPoint(x: 84, y: 36), lower = CGPoint(x: 112, y: 112)
        var shadow = projected
        shadow.translateBy(x: 7, y: 11)
        shadow.addFilter(.blur(radius: 6))
        shadow.fill(shell, with: .color(.black.opacity(0.46)))
        // Pull the molded housing back from the metal rim, with ribs at its rear.
        for slice in stride(from: 49, through: 0, by: -1) {
            var layer = projected
            layer.translateBy(x: CGFloat(slice) * 0.93, y: CGFloat(-slice) * 0.48)
            if slice > 39 {
                layer.translateBy(x: 7, y: 5)
                layer.scaleBy(x: 0.93, y: 0.93)
            }
            let rib = slice > 19 && slice % 7 == 0
            let top = rib ? Color(white: 0.56) : Color(white: 0.34)
            layer.fill(shell, with: gradient([top, graphite, .black], upper, lower))
        }
        projected.fill(shell, with: gradient([.white, silver, Color(white: 0.27), silver], upper, lower))
        projected.stroke(shell, with: .color(.white.opacity(0.70)), lineWidth: 1.1)
        var insert = projected
        insert.translateBy(x: 6, y: 5)
        insert.scaleBy(x: 0.94, y: 0.93)
        insert.fill(shell, with: gradient([.black, graphite, Color(white: 0.15)], upper, lower))
        insert.stroke(shell, with: .color(.black), lineWidth: 2)
        for row in 0..<2 {
            for pin in 0..<8 {
                let x = 43 + CGFloat(pin) * 15.5, y = 52 + CGFloat(row) * 27
                let well = CGRect(x: x, y: y, width: 9.5, height: 16)
                let shape = Path(roundedRect: well, cornerRadius: 2)
                insert.fill(shape, with: .color(.black))
                insert.stroke(shape, with: .color(.white.opacity(0.20)), lineWidth: 0.8)
                let tongue = CGRect(x: x + 3, y: y + 3, width: 3.4, height: 10)
                insert.fill(Path(roundedRect: tongue, cornerRadius: 1), with:
                    gradient([.white, brass, Color(red: 0.42, green: 0.32, blue: 0.14)], tongue.origin,
                             CGPoint(x: tongue.maxX, y: tongue.maxY)))
            }
        }
        var mark = Path()
        mark.move(to: CGPoint(x: 107, y: 28))
        mark.addLine(to: CGPoint(x: 113, y: 25))
        mark.addLine(to: CGPoint(x: 118, y: 25))
        projected.stroke(mark, with: .color(Color(red: 0.79, green: 0.96, blue: 0.44)),
                         style: .init(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
    }
}
