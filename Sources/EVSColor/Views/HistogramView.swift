import EVSColorRender
import SwiftUI

/// Red, green and blue distributions of the graded picture, shadows on the left.
struct HistogramView: View {
    @ObservedObject var model: HistogramModel

    var body: some View {
        Canvas { context, size in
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
            context.fill(path(histogram.red), with: .color(Color(red: 0.85, green: 0.16, blue: 0.16).opacity(0.8)))
            context.fill(path(histogram.green), with: .color(Color(red: 0.12, green: 0.75, blue: 0.2).opacity(0.8)))
            context.fill(path(histogram.blue), with: .color(Color(red: 0.2, green: 0.3, blue: 0.95).opacity(0.8)))
        }
        .frame(height: 64)
        .background(Color.black.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel("Histogram")
    }
}
