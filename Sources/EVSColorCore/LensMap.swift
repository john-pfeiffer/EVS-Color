import Foundation

/// How GoPro stretches the picture of its lens to fill a 16:9 frame.
///
/// Positions are fractions of the width and height measured from the centre, −0.5…0.5.
/// `apply` goes from the recorded frame to the lens's own picture; `inverse` goes back.
struct LensStretch {
    /// Width / height of the lens's own picture.
    let aspect: Double
    /// x′ = x · (x0 + x1·x² + x2·x⁴ + … + xYY·y²)
    let xPowers: [Double]
    let xYY: Double
    /// y′ = y · (y0 + y1·x² + y2·x⁴ + y²·(yYY + yXXYY·x²) + yYYYY·y⁴)
    let yPowers: [Double]
    let yYY: Double
    let yXXYY: Double
    let yYYYY: Double

    /// SuperView, with the numbers GoPro gives in the documentation of its metadata
    /// (gpmf-parser, MAPX and MAPY).
    static let superView = LensStretch(
        aspect: 4.0 / 3.0,
        xPowers: [1.21003927, -1.27584021, 1.77518453], xYY: 0,
        yPowers: [0.9364, -0.3574, 0.3529], yYY: 0.4465, yXXYY: 1.1584, yYYYY: -0.7683)

    /// HyperView, with the numbers HERO11 and later cameras use.
    static let hyperView = LensStretch(
        aspect: 8.0 / 7.0,
        xPowers: [1.5805143, -8.1668825, 74.5198746, -451.5002441, 1551.2922363, -2735.5422363, 1923.1572266], xYY: -0.1086027,
        yPowers: [1.0238225, -0.2639930, 0.2979266], yYY: -0.1025671, yXXYY: 0, yYYYY: 0)

    /// The mapped position and its derivatives.
    private func evaluate(_ x: Double, _ y: Double)
        -> (x: Double, y: Double, xByX: Double, xByY: Double, yByX: Double, yByY: Double) {
        let xx = x * x, yy = y * y
        // Horner's scheme for the even polynomials and their derivatives by x².
        var px = 0.0, pxd = 0.0
        for c in xPowers.reversed() {
            pxd = pxd * xx + px
            px = px * xx + c
        }
        var py = 0.0, pyd = 0.0
        for c in yPowers.reversed() {
            pyd = pyd * xx + py
            py = py * xx + c
        }
        let across = px + xYY * yy
        let down = py + yy * (yYY + yXXYY * xx) + yYYYY * yy * yy
        return (
            x * across, y * down,
            across + 2 * xx * pxd,
            2 * x * xYY * y,
            2 * x * y * (pyd + yy * yXXYY),
            down + 2 * yy * (yYY + yXXYY * xx + 2 * yYYYY * yy))
    }

    func apply(x: Double, y: Double) -> (x: Double, y: Double) {
        let e = evaluate(x, y)
        return (e.x, e.y)
    }

    /// Solved by Newton's method, starting from `guess`. The formulas only hold inside the
    /// frame, so the search, and with it the answer, never leaves it.
    func inverse(x: Double, y: Double, guess: (x: Double, y: Double)) -> (x: Double, y: Double) {
        var px = guess.x, py = guess.y
        for _ in 0..<24 {
            let e = evaluate(px, py)
            let dx = e.x - x, dy = e.y - y
            let determinant = e.xByX * e.yByY - e.xByY * e.yByX
            let nx = min(max(px - (dx * e.yByY - dy * e.xByY) / determinant, -0.5), 0.5)
            let ny = min(max(py - (dy * e.xByX - dx * e.yByX) / determinant, -0.5), 0.5)
            let step = max(abs(nx - px), abs(ny - py))
            px = nx
            py = ny
            if step < 1e-9 { break }
        }
        return (px, py)
    }
}

/// The geometry of straightening a wide-angle frame: from a position in the straightened
/// picture to where the camera recorded it.
///
/// The straightened picture is what an ordinary lens would have taken: a point at an
/// angle θ from the axis lies tan θ from the centre, which is what keeps straight lines
/// straight. The GoPro lens puts it at a radius of θ + 0.052 θ³ instead.
struct LensGeometry {
    /// Fits the lens polynomial GoPro publishes (POLY in the gpmf-parser documentation)
    /// to better than 1% out to the corners.
    static let cubic = 0.052

    /// The angle from the axis to the middle of the frame's short edge, at full Amount.
    static func halfAngle(_ mode: LensMode) -> Double {
        switch mode {
        case .off: return 0
        case .wide, .superView: return 59 * Double.pi / 180
        // HyperView uses the whole sensor, a little more than the others.
        case .hyperView: return 61 * Double.pi / 180
        }
    }

    static func radius(_ angle: Double) -> Double {
        angle + cubic * angle * angle * angle
    }

    static func angle(_ radius: Double) -> Double {
        var a = radius
        for _ in 0..<12 {
            a -= (self.radius(a) - radius) / (1 + 3 * cubic * a * a)
        }
        return a
    }

    let stretch: LensStretch?
    /// Width / height of the recorded frame (1 or more) and of the lens's own picture.
    let frameAspect: Double
    let lensAspect: Double
    /// Radius of the middle of the side edge of the lens's own picture.
    let edgeRadius: Double
    /// Tangent of the angle at the middle of the side edge of the straightened picture.
    private(set) var edgeTangent: Double

    /// `aspect` is the long side of the frame over the short one.
    init?(_ settings: LensSettings, aspect: Double) {
        switch settings.mode {
        case .off: return nil
        case .wide: stretch = nil
        case .superView: stretch = .superView
        case .hyperView: stretch = .hyperView
        }
        frameAspect = aspect
        lensAspect = stretch?.aspect ?? aspect
        // Part of the bend is the whole bend of a less wide lens, so whatever the
        // setting, there is a lens for which straight lines come out straight.
        let across = Self.halfAngle(settings.mode) * min(max(settings.amount / 100, 0.001), 1)
        edgeRadius = Self.radius(across)
        let down = Self.angle(edgeRadius / lensAspect)
        // The edges of a straightened frame bow inwards, so the widest rectangle in it
        // touches them in the middle: at the sides or at top and bottom, whichever is
        // reached first.
        edgeTangent = min(tan(across), aspect * tan(down))
        if let stretch {
            // A stretched frame does not hold quite all of the lens's picture: its corners
            // and a sliver along some edges are missing. Step in until nothing is.
            for _ in 0..<4 {
                edgeTangent *= share(heldBy: stretch)
            }
        }
        edgeTangent /= 1 + min(max(settings.zoom, 0), 100) / 100
    }

    /// How far towards the edges of the straightened picture the recorded frame reaches: 1
    /// when it holds all of it.
    private func share(heldBy stretch: LensStretch) -> Double {
        var share = 1.0
        let steps = 16
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            for (x, y) in [(1, t), (t, 1)] {
                let wanted = lensPosition(x: x, y: y)
                let found = stretch.inverse(x: wanted.x / 2, y: wanted.y / 2, guess: (0, 0))
                let held = stretch.apply(x: found.x, y: found.y)
                if wanted.x > 0 { share = min(share, held.x * 2 / wanted.x) }
                if wanted.y > 0 { share = min(share, held.y * 2 / wanted.y) }
            }
        }
        return share
    }

    /// From the straightened picture to the lens's own. Both are measured from the centre
    /// in fractions of the half-width and half-height.
    func lensPosition(x: Double, y: Double) -> (x: Double, y: Double) {
        let py = y / frameAspect
        let r = (x * x + py * py).squareRoot()
        guard r > 1e-9 else { return (0, 0) }
        let scale = Self.radius(atan(r * edgeTangent)) / edgeRadius / r
        return (x * scale, py * scale * lensAspect)
    }
}

/// Where each point of a straightened picture comes from in the recorded frame, as a
/// table the shader looks up.
///
/// The picture is symmetric about its centre lines, so the table covers one quadrant:
/// entry (i, j) belongs to the point i / (size − 1) of the way from the centre to the side
/// edge and j / (size − 1) of the way to the bottom edge, and holds the distance of its
/// source from the centre in uv, 0…0.5. Between entries it is read linearly, which is
/// good to about an eighth of a pixel on a 5.3K frame.
public struct LensMap: Equatable {
    public static let size = 65

    /// `size` rows of `size` entries, the row nearest the horizontal centre line first.
    public let points: [Vec2]

    /// `aspect` is the width / height of the frame as it is stored. Nil when the lens
    /// correction is off.
    public init?(_ settings: LensSettings, aspect: Double) {
        guard aspect.isFinite, aspect > 0 else { return nil }
        // A frame stored upright is the same picture lying on its side.
        let upright = aspect < 1
        guard let geometry = LensGeometry(settings, aspect: upright ? 1 / aspect : aspect) else { return nil }
        let n = LensMap.size
        var table = [Vec2](repeating: Vec2(0, 0), count: n * n)
        var guess = (x: 0.0, y: 0.0)
        for short in 0..<n {
            guess.x = 0
            for long in 0..<n {
                let p = geometry.lensPosition(x: Double(long) / Double(n - 1), y: Double(short) / Double(n - 1))
                var q = (x: min(p.x / 2, 0.5), y: min(p.y / 2, 0.5))
                if let stretch = geometry.stretch {
                    // The neighbour's answer is the best place to start looking.
                    guess = stretch.inverse(x: q.x, y: q.y, guess: guess)
                    q = guess
                }
                if upright {
                    table[long * n + short] = Vec2(Float(q.y), Float(q.x))
                } else {
                    table[short * n + long] = Vec2(Float(q.x), Float(q.y))
                }
            }
        }
        points = table
    }

    /// The position in the recorded frame of a position in the straightened picture, both
    /// with (0, 0) at the top left of the frame as stored. The twin of `evs_lens` in the
    /// shader: if you change one, change the other.
    public func source(at uv: Vec2) -> Vec2 {
        let n = LensMap.size
        let d = uv - Vec2(0.5, 0.5)
        let px = min(abs(d.x) * 2, 1) * Float(n - 1), py = min(abs(d.y) * 2, 1) * Float(n - 1)
        let ix = min(px.rounded(.down), Float(n - 2)), iy = min(py.rounded(.down), Float(n - 2))
        let fx = px - ix, fy = py - iy
        let i = Int(iy) * n + Int(ix)
        let above = points[i] + (points[i + 1] - points[i]) * fx
        let below = points[i + n] + (points[i + n + 1] - points[i + n]) * fx
        let o = above + (below - above) * fy
        return Vec2(0.5 + (d.x < 0 ? -o.x : o.x), 0.5 + (d.y < 0 ? -o.y : o.y))
    }
}
