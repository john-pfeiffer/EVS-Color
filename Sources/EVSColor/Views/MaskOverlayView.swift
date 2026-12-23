import EVSColorCore
import SwiftUI

/// Outline and handles of the selected mask, drawn over the viewer while the Masks page
/// is open, and the centre of a blur while the Effects page is. It only draws: the Metal
/// view underneath handles the mouse, so zoom and pan keep working.
struct MaskOverlayView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges
    @ObservedObject var viewer: ViewerController

    var body: some View {
        // Everything the drawing needs is read here, on the main actor; the drawing
        // closure itself then works on plain values.
        let layout = viewer.layout
        let aspect = viewer.imageAspect
        let visibleMask = layout.hasImage && !model.showOriginal ? model.editableMask : nil
        let handles = viewer.handles
        let active = viewer.draggedHandle ?? viewer.hoveredHandle
        return Canvas { context, _ in
            let rect = layout.imageRect

            func point(_ p: MaskPoint) -> CGPoint {
                CGPoint(x: rect.minX + CGFloat(p.x) * rect.width, y: rect.minY + CGFloat(p.y) * rect.height)
            }
            // A white line with a dark edge reads on any picture.
            func stroke(_ path: Path, in target: GraphicsContext, dashed: Bool = false) {
                let dash: [CGFloat] = dashed ? [5, 4] : []
                target.stroke(path, with: .color(Color.black.opacity(0.5)), style: StrokeStyle(lineWidth: 3, dash: dash))
                target.stroke(path, with: .color(Color.white.opacity(0.95)), style: StrokeStyle(lineWidth: 1.5, dash: dash))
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
            clipped.clip(to: Path(rect))

            switch visibleMask?.shape ?? .none {
            case .radial:
                guard let mask = visibleMask else { break }
                stroke(polygon(MaskGeometry.ellipse(for: mask, aspect: aspect)), in: context)
                let inner = MaskGeometry.innerScale(for: mask)
                if inner > 0.02 {
                    let path = polygon(MaskGeometry.ellipse(for: mask, aspect: aspect, scale: inner))
                    context.stroke(path, with: .color(Color.white.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                }
            case .linear:
                guard let mask = visibleMask else { break }
                for (offset, dashed) in [(0.0, false), (mask.radiusX / 2, true), (-mask.radiusX / 2, true)] {
                    let (a, b) = MaskGeometry.line(for: mask, aspect: aspect, offset: offset)
                    var path = Path()
                    path.move(to: point(a))
                    path.addLine(to: point(b))
                    stroke(path, in: clipped, dashed: dashed)
                }
            case .none:
                break
            }

            for entry in handles {
                let center = point(entry.point)
                let isActive = entry.handle == active
                if entry.handle == .blurCenter {
                    // A ring around it tells the centre of a blur from a mask.
                    let ring = CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)
                    stroke(Path(ellipseIn: ring), in: context)
                }
                // The handle that moves the whole thing is a little larger than the others.
                let isMain = entry.handle == .mask(.center) || entry.handle == .blurCenter
                let radius: CGFloat = (isMain ? 6 : 5) + (isActive ? 1.5 : 0)
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                if isActive {
                    context.fill(Path(ellipseIn: rect.insetBy(dx: -6, dy: -6)), with: .color(Color.white.opacity(0.22)))
                }
                context.fill(Path(ellipseIn: rect.insetBy(dx: -1.5, dy: -1.5)), with: .color(Color.black.opacity(0.6)))
                context.fill(Path(ellipseIn: rect), with: .color(Color.white))
                if isMain {
                    let dot = CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)
                    context.fill(Path(ellipseIn: dot), with: .color(Color.black.opacity(0.7)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
