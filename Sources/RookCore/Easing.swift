import CoreGraphics
import Foundation

public enum Easing {
    /// A critically damped spring (no bounce), scaled to land exactly at
    /// t = 1. Most of the travel happens early and it settles gently, like
    /// the springs AppKit and SwiftUI use for UI motion.
    public static func spring(_ t: CGFloat) -> CGFloat {
        guard t > 0 else { return 0 }
        guard t < 1 else { return 1 }
        let w: CGFloat = 8
        func f(_ x: CGFloat) -> CGFloat { 1 - (1 + w * x) * exp(-w * x) }
        return f(t) / f(1)
    }

    /// The rect `p` of the way from `a` to `b` (each edge moves linearly).
    public static func interpolate(_ a: CGRect, _ b: CGRect, _ p: CGFloat) -> CGRect {
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * p }
        return CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY),
                      width: mix(a.width, b.width), height: mix(a.height, b.height))
    }
}
