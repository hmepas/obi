import Foundation

/// Binary Space Partitioning tree for a single space.
public final class BSPNode {
    public weak var parent: BSPNode?
    public var windowID: Int?
    public var splitType: SplitType
    public var ratio: Double
    public var first: BSPNode?
    public var second: BSPNode?
    public var frame: Frame

    public var isLeaf: Bool { windowID != nil }

    public init(windowID: Int, frame: Frame = Frame(x: 0, y: 0, w: 0, h: 0)) {
        self.windowID = windowID
        self.splitType = .none
        self.ratio = 0.5
        self.frame = frame
    }

    public init(splitType: SplitType, ratio: Double = 0.5, first: BSPNode, second: BSPNode, frame: Frame = Frame(x: 0, y: 0, w: 0, h: 0)) {
        self.windowID = nil
        self.splitType = splitType
        self.ratio = ratio
        self.first = first
        self.second = second
        self.frame = frame
        first.parent = self
        second.parent = self
    }

    public var isFirstChild: Bool {
        guard let parent else { return false }
        return parent.first === self
    }

    public var isSecondChild: Bool {
        guard let parent else { return false }
        return parent.second === self
    }

    public var splitChildRole: SplitChild {
        guard let parent else { return .none }
        if parent.first === self { return .firstChild }
        if parent.second === self { return .secondChild }
        return .none
    }

    public var parentSplitType: SplitType {
        parent?.splitType ?? .none
    }

    public var sibling: BSPNode? {
        guard let parent else { return nil }
        return parent.first === self ? parent.second : parent.first
    }

    public func leaves() -> [BSPNode] {
        if isLeaf { return [self] }
        var out: [BSPNode] = []
        if let f = first { out.append(contentsOf: f.leaves()) }
        if let s = second { out.append(contentsOf: s.leaves()) }
        return out
    }

    public func findLeaf(windowID id: Int) -> BSPNode? {
        if windowID == id { return self }
        if let found = first?.findLeaf(windowID: id) { return found }
        return second?.findLeaf(windowID: id)
    }

    public func firstLeaf() -> BSPNode? {
        if isLeaf { return self }
        return first?.firstLeaf() ?? second?.firstLeaf()
    }

    public func lastLeaf() -> BSPNode? {
        if isLeaf { return self }
        return second?.lastLeaf() ?? first?.lastLeaf()
    }
}

/// Manages window arrangement for one space across `stack`, `bsp`, and `float` layouts.
public final class SpaceView {
    public var layout: LayoutType
    public private(set) var root: BSPNode?
    public private(set) var stackOrder: [Int] = []
    public var zoomedWindowID: Int?

    public init(layout: LayoutType = .stack) {
        self.layout = layout
    }

    public var managedWindowIDs: [Int] {
        switch layout {
        case .bsp:
            return root?.leaves().compactMap(\.windowID) ?? []
        case .stack:
            return stackOrder
        case .float:
            return []
        }
    }

    public var treeSummary: String {
        switch layout {
        case .float:
            return "float"
        case .stack:
            return "stack[\(stackOrder.map(String.init).joined(separator: ","))]"
        case .bsp:
            guard let root else { return "bsp(empty)" }
            func fmt(_ n: BSPNode) -> String {
                if let wid = n.windowID { return "\(wid)" }
                let s = n.splitType == .vertical ? "V" : "H"
                let f = n.first.map(fmt) ?? "_"
                let sec = n.second.map(fmt) ?? "_"
                return "\(s)(\(f),\(sec))"
            }
            return fmt(root)
        }
    }

    public func contains(windowID: Int) -> Bool {
        stackOrder.contains(windowID) || root?.findLeaf(windowID: windowID) != nil
    }

    public func stackIndex(for windowID: Int) -> Int {
        guard layout == .stack, let idx = stackOrder.firstIndex(of: windowID) else { return 0 }
        return idx + 1
    }

    public func splitInfo(for windowID: Int) -> (SplitType, SplitChild) {
        guard layout == .bsp, let leaf = root?.findLeaf(windowID: windowID) else {
            return (.none, .none)
        }
        return (leaf.parentSplitType, leaf.splitChildRole)
    }

    public func uncleWindowID(for windowID: Int) -> Int? {
        guard layout == .bsp,
              let leaf = root?.findLeaf(windowID: windowID),
              let parent = leaf.parent,
              let grandparent = parent.parent else { return nil }
        let uncleNode = parent.isFirstChild ? grandparent.second : grandparent.first
        guard let uncleNode, uncleNode.isLeaf else { return nil }
        return uncleNode.windowID
    }

    public func insert(
        windowID: Int,
        anchorWindowID: Int?,
        placement: WindowPlacement,
        insertionPoint: InsertionPoint,
        container: Frame,
        gap: Double,
        zoomPersist: Bool
    ) {
        guard !contains(windowID: windowID) else { return }
        if !zoomPersist { zoomedWindowID = nil }

        // Keep stackOrder synced so switching layout preserves order
        if let anchor = anchorWindowID, let idx = stackOrder.firstIndex(of: anchor), insertionPoint == .focused {
            let insertIdx = placement == .firstChild ? idx : min(stackOrder.count, idx + 1)
            stackOrder.insert(windowID, at: insertIdx)
        } else if insertionPoint == .first {
            stackOrder.insert(windowID, at: 0)
        } else {
            stackOrder.append(windowID)
        }

        // Keep BSP tree synced as well
        guard let existingRoot = root else {
            root = BSPNode(windowID: windowID, frame: container)
            return
        }

        // Compute current frames so we split along the anchor's longer axis
        computeBSPFrames(node: existingRoot, area: container, gap: gap)

        let targetLeaf: BSPNode
        switch insertionPoint {
        case .focused:
            if let anchor = anchorWindowID, let found = existingRoot.findLeaf(windowID: anchor) {
                targetLeaf = found
            } else {
                targetLeaf = existingRoot.lastLeaf() ?? existingRoot
            }
        case .first:
            targetLeaf = existingRoot.firstLeaf() ?? existingRoot
        case .last:
            targetLeaf = existingRoot.lastLeaf() ?? existingRoot
        }

        splitLeaf(targetLeaf, inserting: windowID, placement: placement)
    }

    public func remove(windowID: Int, zoomPersist: Bool) {
        if zoomedWindowID == windowID || !zoomPersist {
            zoomedWindowID = nil
        }
        stackOrder.removeAll { $0 == windowID }
        removeFromBSP(windowID: windowID)
    }

    /// Rebuilds the BSP tree from current `stackOrder` if needed when switching into `.bsp`.
    public func setLayout(_ newLayout: LayoutType, container: Frame, gap: Double) {
        layout = newLayout
        if newLayout == .float {
            zoomedWindowID = nil
        }
        if newLayout == .bsp, root == nil, !stackOrder.isEmpty {
            for wid in stackOrder {
                if root == nil {
                    root = BSPNode(windowID: wid, frame: container)
                } else if let existingRoot = root {
                    computeBSPFrames(node: existingRoot, area: container, gap: gap)
                    if let target = existingRoot.lastLeaf() {
                        splitLeaf(target, inserting: wid, placement: .secondChild)
                    }
                }
            }
        }
    }

    /// Computes target frames for all managed windows on this space.
    public func computeFrames(in container: Frame, gap: Double) -> [Int: Frame] {
        switch layout {
        case .float:
            return [:]
        case .stack:
            var out: [Int: Frame] = [:]
            for wid in stackOrder {
                out[wid] = container
            }
            return out
        case .bsp:
            guard let root else { return [:] }
            computeBSPFrames(node: root, area: container, gap: gap)
            var out: [Int: Frame] = [:]
            for leaf in root.leaves() {
                if let wid = leaf.windowID {
                    out[wid] = (zoomedWindowID == wid) ? container : leaf.frame
                }
            }
            return out
        }
    }

    // MARK: - Stack navigation

    public func stackNext(from windowID: Int) -> Int? {
        guard layout == .stack, let idx = stackOrder.firstIndex(of: windowID), idx + 1 < stackOrder.count else {
            return nil
        }
        return stackOrder[idx + 1]
    }

    public func stackPrev(from windowID: Int) -> Int? {
        guard layout == .stack, let idx = stackOrder.firstIndex(of: windowID), idx > 0 else {
            return nil
        }
        return stackOrder[idx - 1]
    }

    public var stackFirst: Int? { layout == .stack ? stackOrder.first : nil }
    public var stackLast: Int? { layout == .stack ? stackOrder.last : nil }

    // MARK: - BSP operations

    public func neighbor(of windowID: Int, direction: Direction, container: Frame, gap: Double) -> Int? {
        guard layout == .bsp, root != nil else { return nil }
        let frames = computeFrames(in: container, gap: gap)
        guard let src = frames[windowID] else { return nil }

        var bestID: Int?
        var bestFrame: Frame?
        var bestPrimary = Double.greatestFiniteMagnitude
        var bestSecondary = Double.greatestFiniteMagnitude
        let eps = 1.0

        for candidateID in frames.keys.sorted() where candidateID != windowID {
            guard let dst = frames[candidateID] else { continue }
            let primaryDist: Double
            let overlap: Double
            let centerDist: Double

            switch direction {
            case .west:
                guard dst.maxX <= src.minX + eps else { continue }
                overlap = min(src.maxY, dst.maxY) - max(src.minY, dst.minY)
                guard overlap > eps else { continue }
                primaryDist = abs(src.minX - dst.maxX)
                centerDist = abs(src.midY - dst.midY)
            case .east:
                guard dst.minX >= src.maxX - eps else { continue }
                overlap = min(src.maxY, dst.maxY) - max(src.minY, dst.minY)
                guard overlap > eps else { continue }
                primaryDist = abs(dst.minX - src.maxX)
                centerDist = abs(src.midY - dst.midY)
            case .north:
                guard dst.maxY <= src.minY + eps else { continue }
                overlap = min(src.maxX, dst.maxX) - max(src.minX, dst.minX)
                guard overlap > eps else { continue }
                primaryDist = abs(src.minY - dst.maxY)
                centerDist = abs(src.midX - dst.midX)
            case .south:
                guard dst.minY >= src.maxY - eps else { continue }
                overlap = min(src.maxX, dst.maxX) - max(src.minX, dst.minX)
                guard overlap > eps else { continue }
                primaryDist = abs(dst.minY - src.maxY)
                centerDist = abs(src.midX - dst.midX)
            }

            let isBetter: Bool
            if primaryDist < bestPrimary - eps {
                isBetter = true
            } else if abs(primaryDist - bestPrimary) <= eps {
                if centerDist < bestSecondary - eps {
                    isBetter = true
                } else if abs(centerDist - bestSecondary) <= eps, let bf = bestFrame {
                    isBetter = (dst.minY < bf.minY - eps) || (abs(dst.minY - bf.minY) <= eps && dst.minX < bf.minX)
                } else {
                    isBetter = false
                }
            } else {
                isBetter = false
            }

            if isBetter {
                bestPrimary = primaryDist
                bestSecondary = centerDist
                bestID = candidateID
                bestFrame = dst
            }
        }
        return bestID
    }

    @discardableResult
    public func swap(windowID a: Int, with b: Int) -> Bool {
        guard layout == .bsp,
              let nodeA = root?.findLeaf(windowID: a),
              let nodeB = root?.findLeaf(windowID: b),
              nodeA !== nodeB else { return false }
        nodeA.windowID = b
        nodeB.windowID = a
        if let ia = stackOrder.firstIndex(of: a), let ib = stackOrder.firstIndex(of: b) {
            stackOrder.swapAt(ia, ib)
        }
        return true
    }

    @discardableResult
    public func warp(windowID: Int, onto targetID: Int, placement: WindowPlacement, container: Frame, gap: Double) -> Bool {
        guard layout == .bsp,
              windowID != targetID,
              let root,
              let sourceLeaf = root.findLeaf(windowID: windowID),
              let targetLeaf = root.findLeaf(windowID: targetID) else { return false }

        // Match yabai's window_manager_warp_window:
        // 1. Direct siblings under the same parent simply swap positions (so h/l and j/k work both ways).
        if let sp = sourceLeaf.parent, let tp = targetLeaf.parent, sp === tp {
            return swap(windowID: windowID, with: targetID)
        }

        // 2. NaturalWarp (asmvik/yabai window_manager.c): capture source center before removal,
        //    then choose firstChild vs secondChild on the target split based on proximity to source.
        computeBSPFrames(node: root, area: container, gap: gap)
        let sourceCenterX = sourceLeaf.frame.midX
        let sourceCenterY = sourceLeaf.frame.midY
        let wasFirstChild = sourceLeaf.isFirstChild

        removeFromBSP(windowID: windowID)
        guard let newRoot = self.root else { return false }
        computeBSPFrames(node: newRoot, area: container, gap: gap)
        guard let newTargetLeaf = newRoot.findLeaf(windowID: targetID) else { return false }

        let area = newTargetLeaf.frame
        let splitType: SplitType = area.w >= area.h ? .vertical : .horizontal
        let firstRect: Frame
        let secondRect: Frame
        if splitType == .vertical {
            let usableW = max(0, area.w - gap)
            let w1 = (usableW * 0.5).rounded()
            let w2 = max(0, usableW - w1)
            firstRect = Frame(x: area.x, y: area.y, w: w1, h: area.h)
            secondRect = Frame(x: area.x + w1 + gap, y: area.y, w: w2, h: area.h)
        } else {
            let usableH = max(0, area.h - gap)
            let h1 = (usableH * 0.5).rounded()
            let h2 = max(0, usableH - h1)
            firstRect = Frame(x: area.x, y: area.y, w: area.w, h: h1)
            secondRect = Frame(x: area.x, y: area.y + h1 + gap, w: area.w, h: h2)
        }

        let df = pow(sourceCenterX - firstRect.midX, 2) + pow(sourceCenterY - firstRect.midY, 2)
        let ds = pow(sourceCenterX - secondRect.midX, 2) + pow(sourceCenterY - secondRect.midY, 2)
        let chosenPlacement: WindowPlacement
        if abs(df - ds) < 1.0 {
            chosenPlacement = wasFirstChild ? .firstChild : .secondChild
        } else {
            chosenPlacement = df < ds ? .firstChild : .secondChild
        }

        splitLeaf(newTargetLeaf, inserting: windowID, placement: chosenPlacement)
        return true
    }

    @discardableResult
    public func rotate(degrees: Int) -> Bool {
        guard layout == .bsp, let root else { return false }
        let normalized = ((degrees % 360) + 360) % 360
        guard normalized == 90 || normalized == 180 || normalized == 270 else { return false }
        let turns = normalized / 90
        for _ in 0..<turns {
            rotateNode90(root)
        }
        return true
    }

    @discardableResult
    public func toggleSplit(for windowID: Int) -> Bool {
        guard layout == .bsp,
              let leaf = root?.findLeaf(windowID: windowID),
              let parent = leaf.parent else { return false }
        parent.splitType = (parent.splitType == .vertical) ? .horizontal : .vertical
        return true
    }

    @discardableResult
    public func resize(windowID: Int, edge: Direction, dx: Double, dy: Double, container: Frame, gap: Double) -> Bool {
        guard layout == .bsp, let root else { return false }
        computeBSPFrames(node: root, area: container, gap: gap)
        guard var current = root.findLeaf(windowID: windowID) else { return false }

        let targetAxis: SplitType = (edge == .west || edge == .east) ? .vertical : .horizontal
        let requiresFirstChild = (edge == .east || edge == .south)

        while let parent = current.parent {
            let matchesSide = requiresFirstChild ? current.isFirstChild : current.isSecondChild
            if parent.splitType == targetAxis && matchesSide {
                let span = (targetAxis == .vertical) ? parent.frame.w : parent.frame.h
                guard span > 0 else { return false }
                let delta = (targetAxis == .vertical) ? dx : dy
                let nextRatio = max(0.1, min(0.9, parent.ratio + delta / span))
                parent.ratio = nextRatio
                return true
            }
            current = parent
        }
        return false
    }

    // MARK: - Internal helpers

    private func splitLeaf(_ leaf: BSPNode, inserting newWindowID: Int, placement: WindowPlacement) {
        guard let oldWindowID = leaf.windowID else { return }
        let splitType: SplitType = leaf.frame.w >= leaf.frame.h ? .vertical : .horizontal
        let existingChild = BSPNode(windowID: oldWindowID)
        let newChild = BSPNode(windowID: newWindowID)
        let firstChild = (placement == .firstChild) ? newChild : existingChild
        let secondChild = (placement == .firstChild) ? existingChild : newChild
        let splitNode = BSPNode(splitType: splitType, ratio: 0.5, first: firstChild, second: secondChild, frame: leaf.frame)

        if let parent = leaf.parent {
            splitNode.parent = parent
            if parent.first === leaf {
                parent.first = splitNode
            } else {
                parent.second = splitNode
            }
        } else {
            root = splitNode
        }
    }

    private func removeFromBSP(windowID: Int) {
        guard let leaf = root?.findLeaf(windowID: windowID) else { return }
        guard let parent = leaf.parent else {
            root = nil
            return
        }
        guard let sibling = leaf.sibling else {
            root = nil
            return
        }
        if let grandparent = parent.parent {
            sibling.parent = grandparent
            if grandparent.first === parent {
                grandparent.first = sibling
            } else {
                grandparent.second = sibling
            }
        } else {
            sibling.parent = nil
            root = sibling
        }
    }

    private func rotateNode90(_ node: BSPNode) {
        guard !node.isLeaf, let first = node.first, let second = node.second else { return }
        if node.splitType == .vertical {
            node.splitType = .horizontal
        } else if node.splitType == .horizontal {
            node.splitType = .vertical
            node.first = second
            node.second = first
            node.ratio = 1.0 - node.ratio
        }
        rotateNode90(node.first!)
        rotateNode90(node.second!)
    }

    private func computeBSPFrames(node: BSPNode, area: Frame, gap: Double) {
        node.frame = area
        guard !node.isLeaf, let first = node.first, let second = node.second else { return }
        switch node.splitType {
        case .vertical:
            let usableW = max(0, area.w - gap)
            let w1 = (usableW * node.ratio).rounded()
            let w2 = max(0, usableW - w1)
            computeBSPFrames(node: first, area: Frame(x: area.x, y: area.y, w: w1, h: area.h), gap: gap)
            computeBSPFrames(node: second, area: Frame(x: area.x + w1 + gap, y: area.y, w: w2, h: area.h), gap: gap)
        case .horizontal:
            let usableH = max(0, area.h - gap)
            let h1 = (usableH * node.ratio).rounded()
            let h2 = max(0, usableH - h1)
            computeBSPFrames(node: first, area: Frame(x: area.x, y: area.y, w: area.w, h: h1), gap: gap)
            computeBSPFrames(node: second, area: Frame(x: area.x, y: area.y + h1 + gap, w: area.w, h: h2), gap: gap)
        case .none:
            computeBSPFrames(node: first, area: area, gap: gap)
            computeBSPFrames(node: second, area: area, gap: gap)
        }
    }
}
