import EVSColorCore
import EVSColorRender
import SwiftUI

/// Red, green and blue distributions of the graded picture, shadows on the left.
struct HistogramView: View {
    @ObservedObject var model: HistogramModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        Canvas { context, size in
            // Quarter marks, so a level can be read off at a glance.
            for quarter in 1...3 {
                let x = (size.width * CGFloat(quarter) / 4).rounded() + 0.5
                var line = Path()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .color(Color.white.opacity(0.06)), lineWidth: 1)
            }

            let histogram = model.histogram
            func path(_ bins: [Float]) -> Path {
                var p = Path()
                guard bins.count > 1 else { return p }
                p.move(to: CGPoint(x: 0, y: size.height))
                for (index, value) in bins.enumerated() {
                    // A square root lifts small counts so quiet parts of the curve stay visible.
                    let height = CGFloat(min(max(value, 0), 1).squareRoot())
                    p.addLine(to: CGPoint(
                        x: CGFloat(index) / CGFloat(bins.count - 1) * size.width,
                        y: size.height * (1 - height)))
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.closeSubpath()
                return p
            }
            context.blendMode = .plusLighter
            context.fill(path(histogram.red), with: .color(Color(red: 0.80, green: 0.20, blue: 0.20).opacity(0.75)))
            context.fill(path(histogram.green), with: .color(Color(red: 0.16, green: 0.68, blue: 0.24).opacity(0.75)))
            context.fill(path(histogram.blue), with: .color(Color(red: 0.24, green: 0.34, blue: 0.90).opacity(0.75)))
        }
        .frame(height: 72)
        .background(Theme.Palette.canvas)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.Palette.ring, lineWidth: 1))
        .accessibilityLabel("Histogram")
    }
}
