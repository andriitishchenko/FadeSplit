import SwiftUI

/// The mascot: a cassette whose reels are its eyes.
struct CassetteView: View {
    enum Mood {
        case calm, hungry, busy, happy
    }

    var mood = Mood.calm
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: mood != .busy || reduceMotion)) { timeline in
            Canvas { context, size in
                let scale = min(size.width / 200, size.height / 140)
                context.translateBy(x: (size.width - 200 * scale) / 2, y: (size.height - 140 * scale) / 2)
                context.scaleBy(x: scale, y: scale)
                let time = timeline.date.timeIntervalSinceReferenceDate
                draw(in: context, angle: mood == .busy ? time.truncatingRemainder(dividingBy: 2) * .pi : 0)
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(in context: GraphicsContext, angle: Double) {
        let line = Color(red: 0.29, green: 0.21, blue: 0.35)
        let body = Path(roundedRect: CGRect(x: 6, y: 6, width: 188, height: 128), cornerRadius: 26)
        context.fill(body, with: .linearGradient(
            Gradient(colors: [Color(red: 1, green: 0.66, blue: 0.79), Color(red: 0.77, green: 0.67, blue: 1)]),
            startPoint: .zero, endPoint: CGPoint(x: 200, y: 140)))
        context.stroke(body, with: .color(line), lineWidth: 5)
        let label = Path(roundedRect: CGRect(x: 24, y: 24, width: 152, height: 78), cornerRadius: 18)
        context.fill(label, with: .color(Color(red: 1, green: 0.97, blue: 0.93)))
        for x in [62.0, 138.0] { drawEye(in: context, x: x, angle: angle, line: line) }
        for x in [38.0, 162.0] {
            context.fill(Path(ellipseIn: CGRect(x: x - 9, y: 78, width: 18, height: 11)),
                         with: .color(Color(red: 1, green: 0.6, blue: 0.7)))
        }
        if mood == .hungry {
            context.fill(Path(ellipseIn: CGRect(x: 89, y: 70, width: 22, height: 25)), with: .color(line))
            context.fill(Path(ellipseIn: CGRect(x: 93, y: 84, width: 14, height: 10)),
                         with: .color(Color(red: 1, green: 0.5, blue: 0.6)))
        } else {
            var smile = Path()
            smile.move(to: CGPoint(x: 88, y: 74))
            smile.addQuadCurve(to: CGPoint(x: 112, y: 74), control: CGPoint(x: 100, y: 92))
            context.stroke(smile, with: .color(line), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        }
        var foot = Path()
        foot.addLines([CGPoint(x: 52, y: 132), CGPoint(x: 62, y: 112), CGPoint(x: 138, y: 112), CGPoint(x: 148, y: 132)])
        context.stroke(foot, with: .color(line), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
    }

    private func drawEye(in context: GraphicsContext, x: Double, angle: Double, line: Color) {
        if mood == .happy {
            var eye = Path()
            eye.move(to: CGPoint(x: x - 14, y: 62))
            eye.addQuadCurve(to: CGPoint(x: x + 14, y: 62), control: CGPoint(x: x, y: 36))
            context.stroke(eye, with: .color(line), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            return
        }
        context.fill(Path(ellipseIn: CGRect(x: x - 19, y: 36, width: 38, height: 38)), with: .color(line))
        var eye = context
        eye.translateBy(x: x, y: 55)
        eye.rotate(by: .radians(angle))
        if mood == .busy {
            for spoke in 0..<3 {
                var path = Path()
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: 11 * cos(Double(spoke) * 2 * .pi / 3), y: 11 * sin(Double(spoke) * 2 * .pi / 3)))
                eye.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            }
        } else {
            eye.fill(Path(ellipseIn: CGRect(x: -10, y: -13, width: 14, height: 14)), with: .color(.white))
            eye.fill(Path(ellipseIn: CGRect(x: 4, y: 4, width: 6, height: 6)), with: .color(.white))
        }
    }
}
