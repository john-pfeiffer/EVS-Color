import Foundation

/// The draggable points of a mask in the viewer.
public enum MaskHandle: String, Equatable, CaseIterable {
    /// Moves the whole mask.
    case center
    /// Radial: sets the width and the rotation.
    case radiusX
    /// Radial: sets the height.
    case radiusY
    /// Linear: sets the rotation and how wide the fade is.
    case edge
}

/// A point in normalised image coordinates: (0, 0) top-left, (1, 1) bottom-right.
public struct MaskPoint: Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Where a mask's handles and outlines sit, and how dragging a handle changes the mask.
///
/// This mirrors the mask maths in the shader: positions are measured in units of the
/// image height (so `aspect` = width / height turns x distances into that unit), and
/// the mask's own axes are rotated clockwise on screen by `rotation` degrees.
public enum MaskGeometry {
    public static let minimumRadius = 0.01

    static func axes(_ m: MaskLayer) -> (ex: (Double, Double), ey: (Double, Double)) {
        let r = m.rotation * .pi / 180
        return ((cos(r), sin(r)), (-sin(r), cos(r)))
    }

    /// A point given in the mask's own axes (height units), as an image position.
    static func point(_ m: MaskLayer, _ a: Double, _ b: Double, aspect: Double) -> MaskPoint {
        let (ex, ey) = axes(m)
        let ox = a * ex.0 + b * ey.0, oy = a * ex.1 + b * ey.1
        return MaskPoint(x: m.centerX + ox / max(aspect, 1e-6), y: m.centerY + oy)
    }

    /// Offset of an image position from the mask centre, in height units.
    static func offset(_ m: MaskLayer, _ p: MaskPoint, aspect: Double) -> (Double, Double) {
        ((p.x - m.centerX) * aspect, p.y - m.centerY)
    }

    public static func handles(for m: MaskLayer, aspect: Double) -> [(handle: MaskHandle, point: MaskPoint)] {
        switch m.shape {
        case .none:
            return []
        case .radial:
            return [
                (.center, MaskPoint(x: m.centerX, y: m.centerY)),
                (.radiusX, point(m, m.radiusX, 0, aspect: aspect)),
                (.radiusY, point(m, 0, -m.radiusY, aspect: aspect)),
            ]
        case .linear:
            return [
                (.center, MaskPoint(x: m.centerX, y: m.centerY)),
                (.edge, point(m, 0, m.radiusX / 2, aspect: aspect)),
            ]
        }
    }

    /// Applies a drag of `handle` to image position `p`.
    public static func move(_ m: inout MaskLayer, handle: MaskHandle, to p: MaskPoint, aspect: Double) {
        let (vx, vy) = offset(m, p, aspect: aspect)
        let length = (vx * vx + vy * vy).squareRoot()
        switch handle {
        case .center:
            m.centerX = min(max(p.x, -0.5), 1.5)
            m.centerY = min(max(p.y, -0.5), 1.5)
        case .radiusX:
            guard length > 1e-6 else { return }
            m.radiusX = max(length, minimumRadius)
            m.rotation = atan2(vy, vx) * 180 / .pi
        case .radiusY:
            let (_, ey) = axes(m)
            m.radiusY = max(abs(vx * ey.0 + vy * ey.1), minimumRadius)
        case .edge:
            guard length > 1e-6 else { return }
            m.radiusX = max(length * 2, minimumRadius)
            // The handle sits along the mask's +y axis, (−sin, cos).
            m.rotation = atan2(-vx, vy) * 180 / .pi
        }
    }

    /// The outline of a radial mask as a closed polygon. `scale` 1 is the outer edge;
    /// `1 − feather` is where the fade begins.
    public static func ellipse(for m: MaskLayer, aspect: Double, scale: Double = 1, segments: Int = 72) -> [MaskPoint] {
        (0..<segments).map { i in
            let t = Double(i) / Double(segments) * 2 * .pi
            return point(m, m.radiusX * scale * cos(t), m.radiusY * scale * sin(t), aspect: aspect)
        }
    }

    /// Fraction of the radius at which a radial mask starts to fade.
    public static func innerScale(for m: MaskLayer) -> Double {
        1 - min(max(m.feather / 100, 0.001), 1)
    }

    /// A line of a linear mask, `offset` height units from the centre line (0 for the
    /// centre line itself, ±radiusX / 2 for the two ends of the fade), long enough to
    /// cross any frame.
    public static func line(for m: MaskLayer, aspect: Double, offset: Double) -> (MaskPoint, MaskPoint) {
        (point(m, -4, offset, aspect: aspect), point(m, 4, offset, aspect: aspect))
    }
}
