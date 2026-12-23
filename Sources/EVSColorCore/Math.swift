import Foundation

public typealias Vec2 = SIMD2<Float>
public typealias Vec3 = SIMD3<Float>
public typealias Vec4 = SIMD4<Float>

// Small shader-style helpers. The reference pipeline is written with these so it
// reads line-for-line like the Metal shader it mirrors.

@inlinable public func dot3(_ a: Vec3, _ b: Vec3) -> Float { (a * b).sum() }
@inlinable public func mixf(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
@inlinable public func mix3(_ a: Vec3, _ b: Vec3, _ t: Float) -> Vec3 { a + (b - a) * t }
@inlinable public func clampf(_ x: Float, _ lo: Float, _ hi: Float) -> Float { min(max(x, lo), hi) }
@inlinable public func saturatef(_ x: Float) -> Float { min(max(x, 0), 1) }
@inlinable public func saturate3(_ v: Vec3) -> Vec3 {
    Vec3(saturatef(v.x), saturatef(v.y), saturatef(v.z))
}
@inlinable public func smoothstepf(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = saturatef((x - e0) / (e1 - e0))
    return t * t * (3 - 2 * t)
}
@inlinable public func pow3(_ v: Vec3, _ e: Float) -> Vec3 {
    Vec3(powf(v.x, e), powf(v.y, e), powf(v.z, e))
}
@inlinable public func pow3(_ v: Vec3, _ e: Vec3) -> Vec3 {
    Vec3(powf(v.x, e.x), powf(v.y, e.y), powf(v.z, e.z))
}
@inlinable public func max3(_ v: Vec3, _ s: Float) -> Vec3 {
    Vec3(max(v.x, s), max(v.y, s), max(v.z, s))
}

/// Rec.709 luma weights, used for every luminance estimate in the pipeline.
public let lumaWeights = Vec3(0.2126, 0.7152, 0.0722)

/// 3×3 matrix in double precision, row-major. Used for building colour matrices
/// on the CPU before they are handed to the shader as float columns.
public struct Mat3: Equatable {
    public var m: [Double]

    public init(_ m: [Double]) {
        precondition(m.count == 9)
        self.m = m
    }

    public static let identity = Mat3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    public static func diagonal(_ a: Double, _ b: Double, _ c: Double) -> Mat3 {
        Mat3([a, 0, 0, 0, b, 0, 0, 0, c])
    }

    public subscript(row: Int, col: Int) -> Double {
        get { m[row * 3 + col] }
        set { m[row * 3 + col] = newValue }
    }

    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                var s = 0.0
                for k in 0..<3 { s += a[i, k] * b[k, j] }
                r[i * 3 + j] = s
            }
        }
        return Mat3(r)
    }

    public static func * (a: Mat3, s: Double) -> Mat3 { Mat3(a.m.map { $0 * s }) }

    public func apply(_ v: [Double]) -> [Double] {
        [
            m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
            m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
            m[6] * v[0] + m[7] * v[1] + m[8] * v[2],
        ]
    }

    public func apply(_ v: Vec3) -> Vec3 {
        let r = apply([Double(v.x), Double(v.y), Double(v.z)])
        return Vec3(Float(r[0]), Float(r[1]), Float(r[2]))
    }

    public var determinant: Double {
        m[0] * (m[4] * m[8] - m[5] * m[7])
            - m[1] * (m[3] * m[8] - m[5] * m[6])
            + m[2] * (m[3] * m[7] - m[4] * m[6])
    }

    public var inverse: Mat3 {
        let d = determinant
        precondition(abs(d) > 1e-15, "singular matrix")
        let inv = 1.0 / d
        return Mat3([
            (m[4] * m[8] - m[5] * m[7]) * inv,
            (m[2] * m[7] - m[1] * m[8]) * inv,
            (m[1] * m[5] - m[2] * m[4]) * inv,
            (m[5] * m[6] - m[3] * m[8]) * inv,
            (m[0] * m[8] - m[2] * m[6]) * inv,
            (m[2] * m[3] - m[0] * m[5]) * inv,
            (m[3] * m[7] - m[4] * m[6]) * inv,
            (m[1] * m[6] - m[0] * m[7]) * inv,
            (m[0] * m[4] - m[1] * m[3]) * inv,
        ])
    }

    /// Column `c` as a float4 (w = 0), the form the shader consumes.
    public func column(_ c: Int) -> Vec4 {
        Vec4(Float(m[c]), Float(m[3 + c]), Float(m[6 + c]), 0)
    }

    /// Row `r` as a float4 with `w` carrying an offset term.
    public func row(_ r: Int, w: Double = 0) -> Vec4 {
        Vec4(Float(m[r * 3]), Float(m[r * 3 + 1]), Float(m[r * 3 + 2]), Float(w))
    }
}
