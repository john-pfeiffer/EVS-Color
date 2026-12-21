import EVSColorCore
import SwiftUI

/// Outline and handles of the selected mask, drawn over the viewer. It only draws:
/// the Metal view underneath handles the mouse, so zoom and pan keep working.
struct MaskOverlayView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var viewer: ViewerController

    var body: some View {
        Canvas { context, _ in
            guard viewer.layout.hasImage, !model.showOriginal, let mask = model.selectedMask, mask.shape != .none else { return }
            let aspect = viewer.imageAspect

            func point(_ p: MaskPoint) -> CGPoint {
                viewer.viewPoint(p)
            }
            func stroke(_ path: Path, dashed: Bool = false) {
                let style = StrokeStyle(lineWidth: 1.5, dash: dashed ? [5, 4] : [])
                context.stroke(path, with: .color(Color.black.opacity(0.55)), style: StrokeStyle(lineWidth: 3, dash: dashed ? [5, 4] : []))
                context.stroke(path, with: .color(Color.white.opacity(0.95)), style: style)
            }
            func polygon(_ points: [MaskPoint]) -> Path {
                var path = Path()
                for (index, p) in points.enumerated() {
                    if index == 0 {
                        path.move(to: point(p))
                    } else {
                        path.addLine(to: point(p))
                    }
                }
                path.closeSubpath()
                return path
            }

            // Lines can run far outside the picture; keep them inside it.
            var clipped = context
            clipped.clip(to: Path(viewer.layout.imageRect))

            switch mask.shape {
            case .radial:
                stroke(polygon(MaskGeometry.ellipse(for: mask, aspect: aspect)))
                let inner = MaskGeometry.innerScale(for: mask)
                if inner > 0.02 {
                    let path = polygon(MaskGeometry.ellipse(for: mask, aspect: aspect, scale: inner))
                    context.stroke(path, with: .color(Color.white.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                }
            case .linear:
                for (offset, dashed) in [(0.0, false), (mask.radiusX / 2, true), (-mask.radiusX / 2, true)] {
                    let (a, b) = MaskGeometry.line(for: mask, aspect: aspect, offset: offset)
                    var path = Path()
                    path.move(to: point(a))
                    path.addLine(to: point(b))
                    let style = StrokeStyle(lineWidth: 1.5, dash: dashed ? [5, 4] : [])
                    clipped.stroke(path, with: .color(Color.black.opacity(0.55)), style: StrokeStyle(lineWidth: 3, dash: dashed ? [5, 4] : []))
                    clipped.stroke(path, with: .color(Color.white.opacity(0.95)), style: style)
                }
            case .none:
                break
            }

            for entry in MaskGeometry.handles(for: mask, aspect: aspect) {
                let center = point(entry.point)
                let radius: CGFloat = entry.handle == .center ? 6 : 5
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: rect.insetBy(dx: -1.5, dy: -1.5)), with: .color(Color.black.opacity(0.6)))
                context.fill(Path(ellipseIn: rect), with: .color(entry.handle == .center ? Color.accentColor : Color.white))
            }
        }
        .allowsHitTesting(false)
    }
}
