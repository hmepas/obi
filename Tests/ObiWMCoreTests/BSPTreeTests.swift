import XCTest
@testable import ObiWMCore

final class BSPTreeTests: XCTestCase {
    let container = Frame(x: 4, y: 2, w: 1432, h: 894)

    func testStackLayoutAndNavigation() {
        let view = SpaceView(layout: .stack)
        view.insert(windowID: 1, anchorWindowID: nil, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        view.insert(windowID: 2, anchorWindowID: 1, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        view.insert(windowID: 3, anchorWindowID: 2, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)

        let frames = view.computeFrames(in: container, gap: 8)
        XCTAssertEqual(frames[1], container)
        XCTAssertEqual(frames[2], container)
        XCTAssertEqual(frames[3], container)

        XCTAssertEqual(view.stackIndex(for: 1), 1)
        XCTAssertEqual(view.stackIndex(for: 2), 2)
        XCTAssertEqual(view.stackIndex(for: 3), 3)
        XCTAssertEqual(view.stackNext(from: 1), 2)
        XCTAssertEqual(view.stackNext(from: 2), 3)
        XCTAssertNil(view.stackNext(from: 3))
        XCTAssertEqual(view.stackPrev(from: 3), 2)
        XCTAssertNil(view.stackPrev(from: 1))
        XCTAssertEqual(view.stackFirst, 1)
        XCTAssertEqual(view.stackLast, 3)
    }

    func testBSPTilingGeometryNeighborsAndUncle() {
        let view = SpaceView(layout: .bsp)
        // Window 1 fills container (1432 x 894 -> landscape, next split vertical)
        view.insert(windowID: 1, anchorWindowID: nil, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        // Window 2 splits vertically -> 1 left, 2 right (each ~712 x 894 -> portrait, next split horizontal)
        view.insert(windowID: 2, anchorWindowID: 1, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        // Window 3 splits window 2 horizontally -> 2 top-right, 3 bottom-right
        view.insert(windowID: 3, anchorWindowID: 2, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)

        let frames = view.computeFrames(in: container, gap: 8)
        guard let f1 = frames[1], let f2 = frames[2], let f3 = frames[3] else {
            return XCTFail("missing frames")
        }

        // Check gap and exact fill
        XCTAssertEqual(f1.x, 4)
        XCTAssertEqual(f1.w + 8 + f2.w, container.w)
        XCTAssertEqual(f2.x, f1.maxX + 8)
        XCTAssertEqual(f2.h + 8 + f3.h, container.h)
        XCTAssertEqual(f3.y, f2.maxY + 8)

        // Neighbors
        XCTAssertEqual(view.neighbor(of: 1, direction: .east, container: container, gap: 8), 2)
        XCTAssertNil(view.neighbor(of: 1, direction: .west, container: container, gap: 8))
        XCTAssertEqual(view.neighbor(of: 2, direction: .west, container: container, gap: 8), 1)
        XCTAssertEqual(view.neighbor(of: 2, direction: .south, container: container, gap: 8), 3)
        XCTAssertEqual(view.neighbor(of: 3, direction: .north, container: container, gap: 8), 2)
        XCTAssertEqual(view.neighbor(of: 3, direction: .west, container: container, gap: 8), 1)

        // Split info and uncle (used by smart-resize.sh!)
        XCTAssertEqual(view.splitInfo(for: 2).0, .horizontal)
        XCTAssertEqual(view.splitInfo(for: 2).1, .firstChild)
        XCTAssertEqual(view.splitInfo(for: 3).0, .horizontal)
        XCTAssertEqual(view.splitInfo(for: 3).1, .secondChild)

        // Uncle of 2 and 3 is window 1 (leaf sibling of their parent under grandparent vertical split!)
        XCTAssertEqual(view.uncleWindowID(for: 2), 1)
        XCTAssertEqual(view.uncleWindowID(for: 3), 1)
        XCTAssertNil(view.uncleWindowID(for: 1))
        XCTAssertEqual(view.splitInfo(for: 1).0, .vertical)
        XCTAssertEqual(view.splitInfo(for: 1).1, .firstChild)
    }

    func testSwapWarpRotateToggleSplitResizeAndZoom() {
        let view = SpaceView(layout: .bsp)
        view.insert(windowID: 1, anchorWindowID: nil, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        view.insert(windowID: 2, anchorWindowID: 1, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        view.insert(windowID: 3, anchorWindowID: 2, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)

        // Resize window 1 east by +100px
        let beforeW1 = view.computeFrames(in: container, gap: 8)[1]!.w
        XCTAssertTrue(view.resize(windowID: 1, edge: .east, dx: 100, dy: 0, container: container, gap: 8))
        let afterW1 = view.computeFrames(in: container, gap: 8)[1]!.w
        XCTAssertGreaterThan(afterW1, beforeW1 + 90)

        // Swap 1 and 2
        XCTAssertTrue(view.swap(windowID: 1, with: 2))
        XCTAssertEqual(view.computeFrames(in: container, gap: 8)[2]?.x, 4)

        // Toggle split for window 1 (now top-right sibling of 3)
        XCTAssertEqual(view.splitInfo(for: 1).0, .horizontal)
        XCTAssertTrue(view.toggleSplit(for: 1))
        XCTAssertEqual(view.splitInfo(for: 1).0, .vertical)

        // Rotate 90
        let rootSplitBefore = view.root?.splitType
        XCTAssertTrue(view.rotate(degrees: 90))
        XCTAssertNotEqual(view.root?.splitType, rootSplitBefore)

        // Zoom fullscreen
        view.zoomedWindowID = 1
        XCTAssertEqual(view.computeFrames(in: container, gap: 8)[1], container)
        // Inserting another window clears zoom when zoomPersist == false
        view.insert(windowID: 4, anchorWindowID: 1, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        XCTAssertNil(view.zoomedWindowID)

        // Warp 4 onto 2
        XCTAssertTrue(view.warp(windowID: 4, onto: 2, placement: .secondChild, container: container, gap: 8))
        XCTAssertEqual(view.managedWindowIDs.count, 4)
    }

    func testWarpBothDirectionsSiblingsAndNaturalWarp() {
        // 1. Two siblings side by side: 1 (left) | 2 (right)
        let two = SpaceView(layout: .bsp)
        two.insert(windowID: 1, anchorWindowID: nil, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        two.insert(windowID: 2, anchorWindowID: 1, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)

        // alt-shift-l (1 -> east onto 2): 1 moves to right, 2 to left
        XCTAssertTrue(two.warp(windowID: 1, onto: 2, placement: .secondChild, container: container, gap: 8))
        var f = two.computeFrames(in: container, gap: 8)
        XCTAssertGreaterThan(f[1]!.x, f[2]!.x)

        // alt-shift-h (1 -> west onto 2): 1 MUST move back to left!
        XCTAssertTrue(two.warp(windowID: 1, onto: 2, placement: .secondChild, container: container, gap: 8))
        f = two.computeFrames(in: container, gap: 8)
        XCTAssertLessThan(f[1]!.x, f[2]!.x)

        // 2. Three windows: 1 (big left), 2 (top-right), 3 (bottom-right)
        let three = SpaceView(layout: .bsp)
        three.insert(windowID: 1, anchorWindowID: nil, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        three.insert(windowID: 2, anchorWindowID: 1, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)
        three.insert(windowID: 3, anchorWindowID: 2, placement: .secondChild, insertionPoint: .focused, container: container, gap: 8, zoomPersist: false)

        // alt-shift-j (2 -> south onto 3): 2 goes bottom, 3 goes top
        XCTAssertTrue(three.warp(windowID: 2, onto: 3, placement: .secondChild, container: container, gap: 8))
        f = three.computeFrames(in: container, gap: 8)
        XCTAssertGreaterThan(f[2]!.y, f[3]!.y)

        // alt-shift-k (2 -> north onto 3): 2 MUST go back to top!
        XCTAssertTrue(three.warp(windowID: 2, onto: 3, placement: .secondChild, container: container, gap: 8))
        f = three.computeFrames(in: container, gap: 8)
        XCTAssertLessThan(f[2]!.y, f[3]!.y)

        // alt-shift-h (3 -> west onto 1, non-sibling NaturalWarp): 3 splits 1 on bottom-left, 2 becomes full right!
        XCTAssertTrue(three.warp(windowID: 3, onto: 1, placement: .secondChild, container: container, gap: 8))
        f = three.computeFrames(in: container, gap: 8)
        XCTAssertEqual(f[2]!.h, container.h)
        XCTAssertEqual(f[3]!.x, f[1]!.x)
        XCTAssertGreaterThan(f[3]!.y, f[1]!.y)
    }
}
