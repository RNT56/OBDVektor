import SwiftUI

/// Small instrument and archive illustrations. Their marks describe the object, independent of vehicle data.
struct WorkspaceIllustration: View {
    enum Subject {
        case faultMemory, identity, controlUnit, recording, caseFolder

        var tint: Color {
            switch self {
            case .faultMemory: AppPage.diagnostics.tint
            case .identity: AppPage.vehicle.tint
            case .controlUnit: AppPage.profiles.tint
            case .recording: AppPage.sessions.tint
            case .caseFolder: AppPage.cases.tint
            }
        }
    }

    let subject: Subject

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 168, size.height / 104)
            context.translateBy(x: (size.width - 168 * scale) / 2, y: (size.height - 104 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            let ink = subject.tint
            func plate(_ rect: CGRect, _ radius: CGFloat, inkAmount: Double = 0.13) {
                let outline = Path(roundedRect: rect, cornerRadius: radius)
                context.fill(outline, with: .color(Palette.panel))
                context.fill(outline, with: .linearGradient(Gradient(colors: [ink.opacity(0.035), ink.opacity(inkAmount)]),
                    startPoint: rect.origin, endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
                context.stroke(outline, with: .color(ink.opacity(0.65)), lineWidth: 1.4)
            }
            func stroke(_ points: [CGPoint], color: Color, width: CGFloat) {
                guard let first = points.first else { return }
                var path = Path()
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
                context.stroke(path, with: .color(color), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            func rule(_ x: CGFloat, _ y: CGFloat, _ length: CGFloat) {
                stroke([CGPoint(x: x, y: y), CGPoint(x: x + length, y: y)], color: ink.opacity(0.48), width: 2)
            }
            func ring(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, color: Color, width: CGFloat) {
                let circle = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                context.stroke(circle, with: .color(color), lineWidth: width)
            }

            switch subject {
            case .faultMemory:
                plate(CGRect(x: 44, y: 13, width: 64, height: 79), 6)
                plate(CGRect(x: 36, y: 8, width: 65, height: 79), 6)
                for row in 0..<4 {
                    let y = CGFloat(24 + row * 13)
                    plate(CGRect(x: 46, y: y, width: 5, height: 5), 1.4)
                    rule(58, y + 2.5, row.isMultiple(of: 2) ? 28 : 19)
                }
                stroke([CGPoint(x: 113, y: 71), CGPoint(x: 130, y: 87)], color: ink, width: 7)
                let lens = Path(ellipseIn: CGRect(x: 81, y: 39, width: 39, height: 39))
                context.fill(lens, with: .color(Palette.panel))
                context.fill(lens, with: .color(ink.opacity(0.12)))
                ring(100.5, 58.5, 19.5, color: ink, width: 3)
                stroke([CGPoint(x: 88, y: 60), CGPoint(x: 94, y: 60), CGPoint(x: 98, y: 51),
                        CGPoint(x: 103, y: 65), CGPoint(x: 106, y: 58), CGPoint(x: 113, y: 58)], color: ink, width: 2)
            case .identity:
                plate(CGRect(x: 26, y: 28, width: 119, height: 62), 9)
                plate(CGRect(x: 22, y: 22, width: 119, height: 62), 9)
                context.draw(Text(Image(systemName: "car.side.fill")).font(.system(size: 36, weight: .regular))
                    .foregroundStyle(ink), at: CGPoint(x: 72, y: 48))
                for (index, width) in [2, 1, 3, 1, 2, 1, 3].enumerated() {
                    let stripe = CGRect(x: 106 + CGFloat(index) * 3.2, y: 39, width: CGFloat(width), height: 19)
                    context.fill(Path(stripe), with: .color(ink.opacity(0.8)))
                }
                rule(36, 70, 53)
                rule(105, 70, 20)
            case .controlUnit:
                let rect = CGRect(x: 61, y: 29, width: 49, height: 47)
                for index in 0..<5 {
                    let y = CGFloat(36 + index * 8)
                    let end = CGFloat(29 - abs(index - 2) * 5)
                    stroke([CGPoint(x: end, y: y - 5), CGPoint(x: end + 12, y: y - 5),
                            CGPoint(x: end + 18, y: y), CGPoint(x: 60, y: y)], color: ink.opacity(0.65), width: 1.6)
                    stroke([CGPoint(x: 110, y: y), CGPoint(x: 128, y: y), CGPoint(x: 135, y: y + 5),
                            CGPoint(x: 159 - end / 2, y: y + 5)], color: ink.opacity(0.65), width: 1.6)
                    ring(end - 2, y - 5, 1.8, color: ink, width: 1.1)
                    let x = CGFloat(70 + 8 * index)
                    stroke([CGPoint(x: x, y: 21), CGPoint(x: x, y: 29)], color: ink, width: 2)
                    stroke([CGPoint(x: x, y: 76), CGPoint(x: x, y: 84)], color: ink, width: 2)
                }
                plate(rect, 5, inkAmount: 0.29)
                plate(rect.insetBy(dx: 8, dy: 8), 3)
                ring(74, 42, 1.6, color: ink, width: 1.5)
            case .recording:
                plate(CGRect(x: 25, y: 28, width: 119, height: 61), 8)
                plate(CGRect(x: 22, y: 22, width: 119, height: 61), 8)
                plate(CGRect(x: 32, y: 31, width: 99, height: 39), 7)
                rule(61, 43, 41)
                rule(60, 59, 43)
                for x: CGFloat in [52, 111] {
                    context.fill(Path(ellipseIn: CGRect(x: x - 14, y: 37, width: 28, height: 28)), with: .color(Palette.panel))
                    ring(x, 51, 14, color: ink, width: 2)
                    ring(x, 51, 5, color: ink.opacity(0.8), width: 2)
                    for spoke in 0..<3 {
                        let angle = Double(spoke) * .pi * 2 / 3
                        stroke([CGPoint(x: x + 7*cos(angle), y: 51 + 7*sin(angle)),
                                CGPoint(x: x + 11*cos(angle), y: 51 + 11*sin(angle))], color: ink, width: 2.8)
                    }
                }
                rule(57, 76, 48)
            case .caseFolder:
                plate(CGRect(x: 30, y: 30, width: 109, height: 59), 7)
                plate(CGRect(x: 38, y: 17, width: 68, height: 65), 4)
                plate(CGRect(x: 56, y: 10, width: 65, height: 65), 4)
                rule(65, 20, 38)
                rule(65, 29, 29)
                var front = Path()
                front.move(to: CGPoint(x: 28, y: 41))
                front.addQuadCurve(to: CGPoint(x: 34, y: 35), control: CGPoint(x: 28, y: 35))
                front.addLine(to: CGPoint(x: 63, y: 35))
                front.addLine(to: CGPoint(x: 72, y: 44))
                front.addLine(to: CGPoint(x: 133, y: 44))
                front.addQuadCurve(to: CGPoint(x: 138, y: 50), control: CGPoint(x: 139, y: 44))
                front.addLine(to: CGPoint(x: 132, y: 84))
                front.addQuadCurve(to: CGPoint(x: 126, y: 89), control: CGPoint(x: 131, y: 89))
                front.addLine(to: CGPoint(x: 36, y: 89))
                front.addQuadCurve(to: CGPoint(x: 30, y: 83), control: CGPoint(x: 30, y: 89))
                front.closeSubpath()
                context.fill(front, with: .color(Palette.panel))
                context.fill(front, with: .linearGradient(Gradient(colors: [ink.opacity(0.30), ink.opacity(0.10)]),
                    startPoint: CGPoint(x: 40, y: 36), endPoint: CGPoint(x: 130, y: 90)))
                context.stroke(front, with: .color(ink), lineWidth: 1.6)
                rule(44, 71, 22)
            }
        }
        .aspectRatio(168 / 104, contentMode: .fit)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
