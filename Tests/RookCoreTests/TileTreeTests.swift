import CoreGraphics
import Testing
@testable import RookCore

@Suite struct TileTreeTests {
    // 1440 wide, 900 tall, origin at 0,0 for readable numbers.
    let area = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func tree(_ ids: [Int], gap: CGFloat = 0) -> TileTree<Int> {
        var t = TileTree<Int>()
        for id in ids { t.insert(id, splitting: t.ids.last, in: area, gap: gap) }
        return t
    }

    @Test func singleWindowFillsArea() {
        let t = tree([1])
        #expect(t.frames(in: area) == [1: area])
    }

    @Test func secondWindowSplitsWideTileSideBySide() {
        let f = tree([1, 2]).frames(in: area)
        #expect(f[1] == CGRect(x: 0, y: 0, width: 720, height: 900))
        #expect(f[2] == CGRect(x: 720, y: 0, width: 720, height: 900))
    }

    @Test func thirdWindowSplitsTallTileTopAndBottom() {
        // Splitting window 2 (720x900, taller than wide) stacks 3 under it.
        let f = tree([1, 2, 3]).frames(in: area)
        #expect(f[1] == CGRect(x: 0, y: 0, width: 720, height: 900))
        #expect(f[2] == CGRect(x: 720, y: 0, width: 720, height: 450))
        #expect(f[3] == CGRect(x: 720, y: 450, width: 720, height: 450))
    }

    @Test func splitsTheTargetNotTheLast() {
        var t = tree([1, 2])
        t.insert(3, splitting: 1, in: area)
        let f = t.frames(in: area)
        #expect(f[1] == CGRect(x: 0, y: 0, width: 720, height: 450))
        #expect(f[3] == CGRect(x: 0, y: 450, width: 720, height: 450))
        #expect(f[2] == CGRect(x: 720, y: 0, width: 720, height: 900))
    }

    @Test func unknownTargetFallsBackToLast() {
        var t = tree([1, 2])
        t.insert(3, splitting: 99, in: area)
        #expect(t.ids == [1, 2, 3])
    }

    @Test func insertingTwiceIsIgnored() {
        var t = tree([1, 2])
        t.insert(2, splitting: 1, in: area)
        #expect(t.ids == [1, 2])
    }

    @Test func gapSeparatesTilesExactly() {
        let f = tree([1, 2, 3], gap: 10).frames(in: area, gap: 10)
        #expect(f[1]!.minX == 0 && f[2]!.maxX == 1440)
        #expect(f[2]!.minX - f[1]!.maxX == 10)
        #expect(f[3]!.minY - f[2]!.maxY == 10)
        #expect(f[3]!.maxY == 900)
    }

    @Test func removingGivesSpaceToSibling() {
        var t = tree([1, 2, 3])
        t.remove(3)
        #expect(t.frames(in: area)[2] == CGRect(x: 720, y: 0, width: 720, height: 900))
        t.remove(1)
        #expect(t.frames(in: area) == [2: area])
        t.remove(2)
        #expect(t.isEmpty)
    }

    @Test func removingAnInnerLeafPromotesTheSubtree() {
        var t = tree([1, 2, 3])
        t.remove(1)
        let f = t.frames(in: area)
        #expect(f[2] == CGRect(x: 0, y: 0, width: 1440, height: 450))
        #expect(f[3] == CGRect(x: 0, y: 450, width: 1440, height: 450))
    }

    @Test func swapExchangesTiles() {
        var t = tree([1, 2, 3])
        let before = t.frames(in: area)
        t.swap(1, 3)
        let after = t.frames(in: area)
        #expect(after[1] == before[3])
        #expect(after[3] == before[1])
        #expect(after[2] == before[2])
    }

    @Test func toggleOrientationFlipsParentSplit() {
        var t = tree([1, 2])
        let flipped = t.toggleOrientation(of: 2)
        #expect(flipped)
        let f = t.frames(in: area)
        #expect(f[1] == CGRect(x: 0, y: 0, width: 1440, height: 450))
        #expect(f[2] == CGRect(x: 0, y: 450, width: 1440, height: 450))
    }

    @Test func toggleOrientationOfLoneWindowDoesNothing() {
        var t = tree([1])
        let alone = t.toggleOrientation(of: 1)
        let missing = t.toggleOrientation(of: 42)
        #expect(!alone && !missing)
        #expect(t.frames(in: area) == [1: area])
    }

    @Test func neighborsFollowGeometry() {
        // 1 | 2
        //   | 3
        let t = tree([1, 2, 3])
        #expect(t.neighbor(of: 1, .right, in: area) == 2) // both overlap; 2 is nearer the top
        #expect(t.neighbor(of: 3, .left, in: area) == 1)
        #expect(t.neighbor(of: 2, .down, in: area) == 3)
        #expect(t.neighbor(of: 3, .up, in: area) == 2)
        #expect(t.neighbor(of: 1, .left, in: area) == nil)
        #expect(t.neighbor(of: 2, .up, in: area) == nil)
    }

    @Test func neighborsWorkWithGaps() {
        let t = tree([1, 2, 3], gap: 10)
        #expect(t.neighbor(of: 3, .left, in: area, gap: 10) == 1)
        #expect(t.neighbor(of: 2, .down, in: area, gap: 10) == 3)
    }

    @Test func neighborTieGoesToTopLeft() {
        // 1 | 2
        //   | 3 4     3 and 4 both sit directly below 2 with equal overlap.
        var t = tree([1, 2, 3])
        t.insert(4, splitting: 3, in: area)
        #expect(t.neighbor(of: 2, .down, in: area) == 3)
        #expect(t.neighbor(of: 4, .left, in: area) == 3)
        #expect(t.neighbor(of: 4, .up, in: area) == 2)
    }
}
