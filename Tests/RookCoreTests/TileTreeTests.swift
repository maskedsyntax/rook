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

@Suite struct TileStackTests {
    let area = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func tree(_ ids: [Int]) -> TileTree<Int> {
        var t = TileTree<Int>()
        for id in ids { t.insert(id, splitting: t.ids.last, in: area) }
        return t
    }

    @Test func stackingClosesTheOldTileAndSharesTheTarget() {
        var t = tree([1, 2, 3]) // 1 | 2 / 3
        let changed1 = t.stack(3, onto: 1)
        #expect(changed1)
        let tiles = t.tiles(in: area)
        #expect(tiles.count == 2)
        #expect(tiles[0].ids == [1, 3])
        #expect(tiles[0].active == 3) // joins on top
        #expect(tiles[1].frame == CGRect(x: 720, y: 0, width: 720, height: 900))
    }

    @Test func stackedWindowsSitBelowTheTabStrip() {
        var t = tree([1, 2])
        t.stack(2, onto: 1)
        let f = t.frames(in: area, tabBar: 30)
        #expect(f[1] == CGRect(x: 0, y: 30, width: 1440, height: 870))
        #expect(f[2] == f[1])
        // A lone window gets no strip.
        #expect(tree([1]).frames(in: area, tabBar: 30)[1] == area)
    }

    @Test func removingTheActiveWindowRaisesTheOneBelow() {
        var t = tree([1, 2, 3])
        t.stack(2, onto: 1)
        t.stack(3, onto: 1) // [1, 2, 3], 3 on top
        t.remove(3)
        #expect(t.tiles(in: area).first?.active == 2)
        t.remove(1)
        #expect(t.tiles(in: area).map(\.ids) == [[2]])
    }

    @Test func unstackSplitsTheTile() {
        var t = tree([1, 2])
        t.stack(2, onto: 1)
        let changed2 = t.unstack(2, in: area)
        #expect(changed2)
        let f = t.frames(in: area)
        #expect(f[1] == CGRect(x: 0, y: 0, width: 720, height: 900))
        #expect(f[2] == CGRect(x: 720, y: 0, width: 720, height: 900))
        let changed3 = t.unstack(1, in: area) // no longer stacked
        #expect(!changed3)
    }

    @Test func cyclingAndActivating() {
        var t = tree([1, 2, 3])
        t.stack(2, onto: 1)
        t.stack(3, onto: 1)
        #expect(t.stackNeighbor(of: 3, offset: 1) == 1) // wraps
        #expect(t.stackNeighbor(of: 1, offset: -1) == 3)
        t.activate(1)
        #expect(t.tiles(in: area).first?.active == 1)
        #expect(tree([1]).stackNeighbor(of: 1, offset: 1) == nil)
    }

    @Test func neighborReturnsTheActiveWindowOfAStack() {
        var t = tree([1, 2, 3]) // 1 | 2 / 3
        t.stack(3, onto: 2)
        #expect(t.neighbor(of: 1, .right, in: area) == 3)
        t.activate(2)
        #expect(t.neighbor(of: 1, .right, in: area) == 2)
    }

    @Test func replaceSwapsBetweenTrees() {
        var a = tree([1, 2])
        var b = tree([7])
        a.replace(2, with: 7)
        b.replace(7, with: 2)
        #expect(a.ids == [1, 7])
        #expect(b.ids == [2])
        a.replace(1, with: 7) // 7 is already there: no duplicates
        #expect(a.ids == [1, 7])
    }

    @Test func swapAcrossStacksKeepsActiveSlot() {
        var t = tree([1, 2, 3])
        t.stack(3, onto: 2) // [2, 3], 3 active
        t.swap(1, 3)
        #expect(t.tiles(in: area).map(\.ids) == [[3], [2, 1]])
        #expect(t.tiles(in: area)[1].active == 1)
    }
}

@Suite struct TileResizeTests {
    let area = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func tree(_ ids: [Int]) -> TileTree<Int> {
        var t = TileTree<Int>()
        for id in ids { t.insert(id, splitting: t.ids.last, in: area) }
        return t
    }

    @Test func moveEdgeOnTheNearSideGrows() {
        var t = tree([1, 2]) // 1 | 2
        let changed4 = t.moveEdge(of: 1, .right, by: 144, in: area)
        #expect(changed4)
        #expect(t.frames(in: area)[1]?.width == 864)
        // For 2, the right side is the screen edge, so its left edge moves right.
        let changed5 = t.moveEdge(of: 2, .right, by: 144, in: area)
        #expect(changed5)
        #expect(t.frames(in: area)[1]?.width == 1008)
    }

    @Test func moveEdgePicksTheNearestMatchingSplit() {
        var t = tree([1, 2, 3]) // 1 | 2 / 3
        let changed6 = t.moveEdge(of: 2, .down, by: 90, in: area)
        #expect(changed6)
        #expect(t.frames(in: area)[2]?.height == 540)
        #expect(t.frames(in: area)[1]?.width == 720) // outer split untouched
        let changed7 = t.moveEdge(of: 3, .left, by: 72, in: area)
        #expect(changed7)
        #expect(t.frames(in: area)[1]?.width == 648)
    }

    @Test func moveEdgeIsClampedAndReportsNoAxis() {
        var t = tree([1, 2])
        t.moveEdge(of: 1, .right, by: 5000, in: area)
        #expect(t.frames(in: area)[2]?.width == 144) // 10% minimum
        let changed8 = t.moveEdge(of: 1, .right, by: 10, in: area) // already at the limit
        #expect(!changed8)
        let changed9 = t.moveEdge(of: 1, .down, by: 10, in: area) // no vertical split
        #expect(!changed9)
        var lone = tree([1])
        let changed10 = lone.moveEdge(of: 1, .left, by: 10, in: area)
        #expect(!changed10)
    }

    @Test func fitFollowsAHandResize() {
        var t = tree([1, 2, 3]) // 1 | 2 / 3
        let old = t.frames(in: area)[2]!
        var new = old
        new.origin.x -= 100 // dragged 2's left edge left
        new.size.width += 100
        new.size.height += 50 // and its bottom edge down
        let changed11 = t.fit(2, from: old, to: new, in: area)
        #expect(changed11)
        let f = t.frames(in: area)
        #expect(f[1]?.width == 620)
        #expect(f[2] == CGRect(x: 620, y: 0, width: 820, height: 500))
        #expect(f[3]?.minY == 500)
    }

    @Test func fitWithGapsLandsOnTheNewEdge() {
        var t = TileTree<Int>()
        t.insert(1, splitting: nil, in: area, gap: 10)
        t.insert(2, splitting: 1, in: area, gap: 10)
        let old = t.frames(in: area, gap: 10)[2]!
        var new = old
        new.origin.x += 65
        new.size.width -= 65
        t.fit(2, from: old, to: new, in: area, gap: 10)
        let f = t.frames(in: area, gap: 10)
        #expect(f[2]!.minX == new.minX)
        #expect(f[2]!.minX - f[1]!.maxX == 10)
    }

    @Test func fitIgnoresEdgesOnTheBorder() {
        var t = tree([1, 2])
        let old = t.frames(in: area)[1]!
        var new = old
        new.origin.x += 40 // left edge is the screen edge: nothing to move
        new.size.width -= 40
        let changed12 = t.fit(1, from: old, to: new, in: area)
        #expect(!changed12)
    }

    @Test func nearestWorksAcrossRects() {
        // Two displays side by side; from the right edge of the left one.
        let from = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let candidates = [(7, CGRect(x: 1440, y: 0, width: 960, height: 500)),
                          (8, CGRect(x: 1440, y: 500, width: 960, height: 580))]
        #expect(TileTree<Int>.nearest(from: from, .right, among: candidates) == 7) // overlaps 500pt vs 400pt
        #expect(TileTree<Int>.nearest(from: from, .left, among: candidates) == nil)
    }
}
