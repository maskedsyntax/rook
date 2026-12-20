import CoreGraphics
import Testing
@testable import RookCore

@Suite struct EasingTests {
    @Test func springStartsAndLandsExactly() {
        #expect(Easing.spring(0) == 0)
        #expect(Easing.spring(1) == 1)
        #expect(Easing.spring(-1) == 0)
        #expect(Easing.spring(2) == 1)
    }

    @Test func springIsMonotonicAndFrontLoaded() {
        var previous: CGFloat = 0
        for i in 1...100 {
            let v = Easing.spring(CGFloat(i) / 100)
            #expect(v >= previous) // never overshoots back: no bounce
            #expect(v <= 1)
            previous = v
        }
        #expect(Easing.spring(0.5) > 0.85) // most of the travel happens early
    }

    @Test func interpolateMovesEveryEdge() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        let b = CGRect(x: 100, y: 50, width: 300, height: 200)
        #expect(Easing.interpolate(a, b, 0) == a)
        #expect(Easing.interpolate(a, b, 1) == b)
        #expect(Easing.interpolate(a, b, 0.5) == CGRect(x: 50, y: 25, width: 200, height: 150))
    }
}
