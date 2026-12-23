import Foundation

/// IEEE 754 half-precision conversion. Written out by hand so it works on every
/// platform (Swift's `Float16` is unavailable on Intel macOS).
public enum HalfFloat {
    public static func toFloat(_ h: UInt16) -> Float {
        let sign = UInt32(h & 0x8000) << 16
        let exp = UInt32(h & 0x7C00) >> 10
        let mant = UInt32(h & 0x03FF)
        var bits: UInt32
        if exp == 0 {
            if mant == 0 {
                bits = sign
            } else {
                // Subnormal: normalise.
                var e: UInt32 = 0
                var m = mant
                while (m & 0x0400) == 0 {
                    m <<= 1
                    e += 1
                }
                m &= 0x03FF
                bits = sign | ((127 - 15 + 1 - e) << 23) | (m << 13)
            }
        } else if exp == 0x1F {
            bits = sign | 0x7F80_0000 | (mant << 13)
        } else {
            bits = sign | ((exp + (127 - 15)) << 23) | (mant << 13)
        }
        return Float(bitPattern: bits)
    }

    public static func fromFloat(_ f: Float) -> UInt16 {
        let bits = f.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xFF)
        var mant = bits & 0x007F_FFFF
        if exp == 0xFF {
            // Inf / NaN
            return sign | 0x7C00 | (mant != 0 ? 0x0200 : 0)
        }
        let e = exp - 127 + 15
        if e >= 0x1F {
            return sign | 0x7C00 // overflow → inf
        }
        if e <= 0 {
            if e < -10 {
                return sign // underflow → 0
            }
            // Subnormal half.
            mant |= 0x0080_0000
            let shift = UInt32(14 - e)
            var half = UInt16(truncatingIfNeeded: mant >> shift)
            // Round to nearest.
            if (mant >> (shift - 1)) & 1 == 1 {
                half &+= 1
            }
            return sign | half
        }
        var half = sign | UInt16(e << 10) | UInt16(truncatingIfNeeded: mant >> 13)
        if mant & 0x0000_1000 != 0 {
            half &+= 1 // round; carries correctly into the exponent
        }
        return half
    }
}
