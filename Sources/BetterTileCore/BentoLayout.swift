import Foundation

public enum SplitAxis: String, Sendable {
    case horizontal
    case vertical
}

/// Derives a UUID from text. The same text always gives the same identifier,
/// so identity survives recomputing a layout.
func stableUUID(_ source: String) -> UUID {
    func fnv1a(_ string: String, seed: UInt64) -> UInt64 {
        string.utf8.reduce(seed) { hash, byte in (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
    }
    let high = String(format: "%016llx", fnv1a(source, seed: 14_695_981_039_346_656_037))
    let low = String(format: "%016llx", fnv1a(String(source.reversed()), seed: 7_807_828_912_877_952_651))
    let hex = high + low
    let text = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20).prefix(12))"
    return UUID(uuidString: text)!
}

public struct BentoLayoutMetrics: Hashable, Sendable {
    public var paneGap: Double
    /// Space reserved at the top of every pane, above its window. Tabbed uses
    /// it for the tab strip. Pane geometry and boundaries do not change; the
    /// window's frame starts below the reserve, and each pane's minimum height
    /// includes it.
    public var contentTopInset: Double
    /// The smallest an empty pane may become. Bento lets vacancies collapse;
    /// Tabbed keeps empty panes large enough to receive a tab.
    public var vacantMinimumSize: BTSize

    public init(paneGap: Double = 0, contentTopInset: Double = 0, vacantMinimumSize: BTSize = BTSize(width: 0, height: 0)) {
        self.paneGap = min(12, max(0, paneGap))
        self.contentTopInset = contentTopInset.isFinite ? min(120, max(0, contentTopInset)) : 0
        self.vacantMinimumSize = BTSize(
            width: vacantMinimumSize.width.isFinite ? max(0, vacantMinimumSize.width) : 0,
            height: vacantMinimumSize.height.isFinite ? max(0, vacantMinimumSize.height) : 0
        )
    }

    public static let gapless = BentoLayoutMetrics()

    /// The window frame inside a pane frame.
    public func contentFrame(forPane frame: BTRect) -> BTRect {
        guard contentTopInset > 0 else { return frame }
        let inset = min(contentTopInset, frame.size.height)
        return BTRect(x: frame.minX, y: frame.minY + inset, width: frame.size.width, height: frame.size.height - inset)
    }

    /// Window request and reference area. Snap content edges after the reserve,
    /// so even a fractional reserve cannot make origin and size round separately.
    public func windowFrame(forPane frame: BTRect) -> BTRect {
        contentFrame(forPane: frame).snappedToWholePoints()
    }

    /// Window minimums expressed as pane minimums: the reserve is added to
    /// each window's minimum height.
    public func paneConstraints(
        _ constraints: [WindowID: WindowConstraints],
        for windowIDs: [WindowID]
    ) -> [WindowID: WindowConstraints] {
        guard contentTopInset > 0 else { return constraints }
        var result = constraints
        for id in windowIDs {
            var value = constraints[id] ?? WindowConstraints()
            value.minimumSize.height += contentTopInset
            result[id] = value
        }
        return result
    }
}

/// An ordered, same-axis partition. Ratios describe each child's share of the
/// usable extent after pane gaps are removed. Boundary identifiers remain
/// stable while ratios change so overlays never need geometry-derived IDs.
public struct BentoPartition: Hashable, Sendable {
    public var id: UUID
    public var axis: SplitAxis
    public var children: [BentoNode]
    public var ratios: [Double]
    public var boundaryIDs: [UUID]
    public var lockedBoundaryIDs: Set<UUID>

    public init(
        id: UUID = UUID(),
        axis: SplitAxis,
        children: [BentoNode],
        ratios: [Double] = [],
        boundaryIDs: [UUID] = [],
        lockedBoundaryIDs: Set<UUID> = []
    ) {
        precondition(children.count >= 2, "A Bento partition needs at least two children.")
        self.id = id
        self.axis = axis
        self.children = children
        self.ratios = Self.normalizedRatios(ratios, count: children.count)
        self.boundaryIDs = boundaryIDs.count == children.count - 1
            ? boundaryIDs
            : (0..<(children.count - 1)).map { _ in UUID() }
        self.lockedBoundaryIDs = lockedBoundaryIDs.intersection(self.boundaryIDs)
    }

    public init(
        id: UUID = UUID(),
        axis: SplitAxis,
        weight: Double = 0.5,
        isLocked: Bool = false,
        first: BentoNode,
        second: BentoNode
    ) {
        let weight = min(0.9, max(0.1, weight))
        self.init(
            id: id,
            axis: axis,
            children: [first, second],
            ratios: [weight, 1 - weight],
            boundaryIDs: [id],
            lockedBoundaryIDs: isLocked ? [id] : []
        )
    }

    public var isLocked: Bool { !lockedBoundaryIDs.isEmpty }

    public func cumulativeRatio(at boundaryIndex: Int) -> Double {
        ratios.prefix(boundaryIndex + 1).reduce(0, +)
    }

    public mutating func setCumulativeRatio(_ value: Double, at boundaryIndex: Int) {
        guard ratios.indices.contains(boundaryIndex), boundaryIndex < ratios.count - 1,
              !lockedBoundaryIDs.contains(boundaryIDs[boundaryIndex])
        else { return }
        let fixedPrefix = ratios.prefix(boundaryIndex).reduce(0, +)
        let adjacentTotal = ratios[boundaryIndex] + ratios[boundaryIndex + 1]
        guard adjacentTotal > 0 else { return }
        let first = min(adjacentTotal - 0.000_001, max(0.000_001, value - fixedPrefix))
        ratios[boundaryIndex] = first
        ratios[boundaryIndex + 1] = adjacentTotal - first
        ratios = Self.normalizedRatios(ratios, count: children.count)
    }

    private static func normalizedRatios(_ values: [Double], count: Int) -> [Double] {
        let candidates = values.count == count ? values.map { max(0.000_001, $0) } : Array(repeating: 1, count: count)
        let total = candidates.reduce(0, +)
        return candidates.map { $0 / total }
    }
}

public indirect enum BentoNode: Hashable, Sendable {
    case leaf(WindowID)
    case vacant(UUID)
    case partition(BentoPartition)

    /// Stop at the first matching leaf without collecting every ID.
    public func contains(windowID: WindowID) -> Bool {
        switch self {
        case let .leaf(id): id == windowID
        case .vacant: false
        case let .partition(partition): partition.children.contains { $0.contains(windowID: windowID) }
        }
    }

    public var windowIDs: [WindowID] {
        if case let .leaf(id) = self { return [id] }
        var result: [WindowID] = []
        appendWindowIDs(to: &result)
        return result
    }

    private func appendWindowIDs(to result: inout [WindowID]) {
        switch self {
        case let .leaf(id): result.append(id)
        case .vacant: break
        case let .partition(partition):
            for child in partition.children { child.appendWindowIDs(to: &result) }
        }
    }
}

public struct BentoLayoutState: Hashable, Sendable {
    public var root: BentoNode? {
        didSet { root = root.map(Self.withDistinctBoundaryIDs) }
    }

    public var floatingWindowIDs: Set<WindowID>
    public var metrics: BentoLayoutMetrics

    public init(
        root: BentoNode? = nil,
        floatingWindowIDs: Set<WindowID> = [],
        metrics: BentoLayoutMetrics = .gapless
    ) {
        self.root = root.map { Self.withDistinctBoundaryIDs(Self.normalized($0)) }
        self.floatingWindowIDs = floatingWindowIDs
        self.metrics = metrics
    }

    public var branches: [BentoBranchDescriptor] {
        guard let root else { return [] }
        func collect(_ node: BentoNode, depth: Int) -> [BentoBranchDescriptor] {
            switch node {
            case .leaf, .vacant: return []
            case let .partition(partition):
                let boundaries = partition.boundaryIDs.indices.map { index in
                    BentoBranchDescriptor(
                        id: partition.boundaryIDs[index],
                        axis: partition.axis,
                        weight: partition.cumulativeRatio(at: index),
                        isLocked: partition.lockedBoundaryIDs.contains(partition.boundaryIDs[index]),
                        depth: depth
                    )
                }
                return boundaries + partition.children.flatMap { collect($0, depth: depth + 1) }
            }
        }
        return collect(root, depth: 0)
    }

    public mutating func insert(_ windowID: WindowID, in bounds: BTRect, currentFrames: [WindowID: BTRect] = [:]) {
        guard !floatingWindowIDs.contains(windowID), root?.contains(windowID: windowID) != true else { return }
        guard let root else {
            self.root = .leaf(windowID)
            return
        }
        if let slot = vacantFrames(for: root, in: bounds).max(by: { $0.value.area < $1.value.area })?.key {
            self.root = replacingVacant(slot, in: root, with: .leaf(windowID))
            return
        }
        let leaves = frames(for: root, in: bounds).keys.sorted()
        var best: (score: Double, id: WindowID, node: BentoNode)?
        for leafID in leaves {
            let candidate = replacingLeaf(leafID, in: root, transform: { leafFrame in
                let axis: SplitAxis = leafFrame.size.width >= leafFrame.size.height ? .vertical : .horizontal
                let id = stableBranchID(first: leafID, second: windowID)
                return .partition(BentoPartition(
                    id: id, axis: axis,
                    children: [.leaf(leafID), .leaf(windowID)],
                    boundaryIDs: [id]
                ))
            }, bounds: bounds)
            let candidateFrames = frames(for: candidate, in: bounds)
            let score = disruptionScore(candidateFrames: candidateFrames, currentFrames: currentFrames, excluding: windowID, bounds: bounds)
            if best == nil || score < best!.score || (score == best!.score && leafID < best!.id) {
                best = (score, leafID, candidate)
            }
        }
        self.root = Self.normalized(best?.node ?? root)
    }

    public mutating func remove(_ windowID: WindowID) {
        floatingWindowIDs.remove(windowID)
        root = root.flatMap { removing(windowID, from: $0) }
    }

    /// Leaves the leaf's region empty. Repeated proposals produce the same UUID.
    @discardableResult
    public mutating func vacate(_ windowID: WindowID) -> UUID? {
        guard let root, root.contains(windowID: windowID) else { return nil }
        let existing = Set(Self.vacancyIDs(in: root))
        let seed = "followed-vacancy:" + windowID.rawValue
        var id = stableUUID(seed)
        var collision = 0
        while existing.contains(id) {
            collision += 1
            id = stableUUID(seed + ":\(collision)")
        }
        func replace(_ node: BentoNode) -> BentoNode {
            switch node {
            case let .leaf(occupant): return occupant == windowID ? .vacant(id) : node
            case .vacant: return node
            case var .partition(partition):
                partition.children = partition.children.map(replace)
                return .partition(partition)
            }
        }
        self.root = replace(root)
        return id
    }

    /// Puts a window into one empty slot. Returns false when the slot does
    /// not exist or the window is already in the tree.
    @discardableResult
    public mutating func fillVacancy(_ vacancyID: UUID, with windowID: WindowID) -> Bool {
        guard let root, !root.contains(windowID: windowID),
              Self.vacancyIDs(in: root).contains(vacancyID) else { return false }
        self.root = replacingVacant(vacancyID, in: root, with: .leaf(windowID))
        floatingWindowIDs.remove(windowID)
        return true
    }

    /// Removes every empty slot. The panes beside each slot share its space
    /// in proportion to their sizes. A tree of only empty slots becomes empty.
    public mutating func removeVacancies() {
        root = root.flatMap { pruning($0) { if case .vacant = $0 { true } else { false } } }
    }

    private static func vacancyIDs(in node: BentoNode) -> [UUID] {
        switch node {
        case .leaf: []
        case let .vacant(id): [id]
        case let .partition(partition): partition.children.flatMap(vacancyIDs)
        }
    }

    public mutating func setFloating(_ floating: Bool, windowID: WindowID) {
        if floating {
            floatingWindowIDs.insert(windowID)
            root = root.flatMap { removing(windowID, from: $0) }
        } else {
            floatingWindowIDs.remove(windowID)
        }
    }

    /// Moves one normalized partition boundary in screen coordinates. Only
    /// the two panes touching that boundary change size; siblings elsewhere in
    /// the partition keep their ratios and frames.
    @discardableResult
    public mutating func setBoundaryCoordinate(_ coordinate: Double, branchID: UUID, in bounds: BTRect) -> Bool {
        guard coordinate.isFinite, let root else { return false }
        let normalizedRoot = Self.normalized(root)

        func update(_ node: BentoNode, rect: BTRect) -> (BentoNode, Bool) {
            switch node {
            case .leaf, .vacant:
                return (node, false)
            case var .partition(partition):
                if let index = partition.boundaryIDs.firstIndex(of: branchID) {
                    guard !partition.lockedBoundaryIDs.contains(branchID) else { return (node, false) }
                    let extent = partition.axis == .vertical ? rect.size.width : rect.size.height
                    let usable = extent - metrics.paneGap * Double(partition.children.count - 1)
                    guard usable > 0 else { return (node, false) }
                    let start = partition.axis == .vertical ? rect.minX : rect.minY
                    let cumulative = (coordinate - start
                        - metrics.paneGap * Double(index)
                        - metrics.paneGap / 2) / usable
                    partition.setCumulativeRatio(cumulative, at: index)
                    return (.partition(partition), true)
                }
                let rects = partitionChildRects(partition, in: rect)
                for index in partition.children.indices {
                    let (child, found) = update(partition.children[index], rect: rects[index])
                    if found {
                        partition.children[index] = child
                        return (.partition(partition), true)
                    }
                }
                return (.partition(partition), false)
            }
        }

        let (updated, found) = update(normalizedRoot, rect: bounds)
        if found { self.root = updated }
        return found
    }

    public mutating func swap(_ first: WindowID, _ second: WindowID) {
        guard first != second else { return }
        root = root.map { swapping(first, second, in: $0) }
    }

    @discardableResult
    public mutating func replace(_ targetWindowID: WindowID, with windowID: WindowID) -> Bool {
        guard targetWindowID != windowID,
              let root,
              root.contains(windowID: targetWindowID),
              !root.contains(windowID: windowID)
        else { return false }

        func replacing(_ node: BentoNode) -> BentoNode {
            switch node {
            case let .leaf(candidate):
                return candidate == targetWindowID ? .leaf(windowID) : node
            case .vacant:
                return node
            case var .partition(partition):
                partition.children = partition.children.map(replacing)
                return .partition(partition)
            }
        }

        self.root = replacing(root)
        floatingWindowIDs.remove(windowID)
        return true
    }

    /// Exchanges a floating window with a pane.
    ///
    /// The floating window takes the pane's place in the tree and the pane's
    /// previous occupant floats in its stead, so the layout keeps its shape and
    /// its pane count while the user swaps which window occupies a slot. This
    /// is what makes an overflow window useful rather than merely visible: it
    /// can be brought into the layout without the layout being rebuilt.
    @discardableResult
    public mutating func exchangeFloating(
        _ floatingWindowID: WindowID,
        withPaneOf paneWindowID: WindowID
    ) -> Bool {
        guard floatingWindowID != paneWindowID,
              floatingWindowIDs.contains(floatingWindowID),
              root?.contains(windowID: paneWindowID) == true,
              replace(paneWindowID, with: floatingWindowID)
        else { return false }
        setFloating(true, windowID: paneWindowID)
        return true
    }

    /// Splits a pane along its longer side: a wide pane gets the new pane
    /// beside it, a tall pane gets it below. A square pane splits side by side.
    public mutating func split(_ targetWindowID: WindowID, inserting windowID: WindowID, in bounds: BTRect) {
        let frame = paneFrames(in: bounds)[targetWindowID]
        let axis: SplitAxis = frame.map { $0.size.width >= $0.size.height ? .vertical : .horizontal } ?? .vertical
        split(targetWindowID, inserting: windowID, axis: axis, in: bounds)
    }

    public mutating func split(
        _ targetWindowID: WindowID,
        inserting windowID: WindowID,
        axis: SplitAxis,
        sourceComesFirst: Bool = false,
        in bounds: BTRect
    ) {
        guard let root, targetWindowID != windowID,
              root.contains(windowID: targetWindowID),
              !root.contains(windowID: windowID)
        else { return }
        self.root = Self.normalized(replacingLeaf(targetWindowID, in: root, transform: { _ in
            let id = stableBranchID(first: targetWindowID, second: windowID)
            let children: [BentoNode] = sourceComesFirst
                ? [.leaf(windowID), .leaf(targetWindowID)]
                : [.leaf(targetWindowID), .leaf(windowID)]
            return .partition(BentoPartition(
                id: id, axis: axis,
                children: children,
                boundaryIDs: [id]
            ))
        }, bounds: bounds))
        floatingWindowIDs.remove(windowID)
    }

    public mutating func insertAtRoot(
        _ windowID: WindowID,
        edge: BentoPaneDropPosition,
        ratio: Double = 0.5
    ) -> Bool {
        guard let root, let axis = edge.axis,
              !root.contains(windowID: windowID)
        else { return false }
        let source = BentoNode.leaf(windowID)
        let children = edge.sourceComesFirst ? [source, root] : [root, source]
        let sourceRatio = min(0.9, max(0.1, ratio))
        let ratios = edge.sourceComesFirst
            ? [sourceRatio, 1 - sourceRatio]
            : [1 - sourceRatio, sourceRatio]
        let boundaryID = stableBranchID(
            first: children[0].windowIDs.first ?? windowID,
            second: children[1].windowIDs.first ?? windowID
        )
        self.root = Self.normalized(.partition(BentoPartition(
            id: boundaryID,
            axis: axis,
            children: children,
            ratios: ratios,
            boundaryIDs: [boundaryID]
        )))
        floatingWindowIDs.remove(windowID)
        return true
    }

    /// Moves a window beside another pane. Its old leaf collapses locally,
    /// then the target is split without invoking a full-display template.
    @discardableResult
    public mutating func reinsert(
        _ sourceWindowID: WindowID,
        beside targetWindowID: WindowID,
        edge: BentoPaneDropPosition
    ) -> Bool {
        guard sourceWindowID != targetWindowID,
              let axis = edge.axis,
              root?.contains(windowID: targetWindowID) == true
        else { return false }

        func directLeafIndex(_ id: WindowID, in children: [BentoNode]) -> Int? {
            children.firstIndex {
                guard case let .leaf(candidate) = $0 else { return false }
                return candidate == id
            }
        }

        func reorderSiblings(in node: BentoNode) -> (node: BentoNode, changed: Bool) {
            switch node {
            case .leaf, .vacant:
                return (node, false)
            case var .partition(partition):
                if partition.axis == axis,
                   let sourceIndex = directLeafIndex(sourceWindowID, in: partition.children),
                   directLeafIndex(targetWindowID, in: partition.children) != nil {
                    let source = partition.children.remove(at: sourceIndex)
                    let sourceRatio = partition.ratios.remove(at: sourceIndex)
                    guard let targetIndex = directLeafIndex(targetWindowID, in: partition.children) else {
                        return (node, false)
                    }
                    let insertionIndex = edge.sourceComesFirst ? targetIndex : targetIndex + 1
                    partition.children.insert(source, at: insertionIndex)
                    partition.ratios.insert(sourceRatio, at: insertionIndex)
                    return (.partition(BentoPartition(
                        id: partition.id,
                        axis: partition.axis,
                        children: partition.children,
                        ratios: partition.ratios,
                        boundaryIDs: partition.boundaryIDs,
                        lockedBoundaryIDs: partition.lockedBoundaryIDs
                    )), true)
                }
                for index in partition.children.indices {
                    let result = reorderSiblings(in: partition.children[index])
                    if result.changed {
                        partition.children[index] = result.node
                        return (.partition(partition), true)
                    }
                }
                return (.partition(partition), false)
            }
        }

        func insertBesideTarget(in node: BentoNode) -> (node: BentoNode, changed: Bool) {
            switch node {
            case let .leaf(candidate):
                guard candidate == targetWindowID else { return (node, false) }
                let sourceLeaf = BentoNode.leaf(sourceWindowID)
                let targetLeaf = BentoNode.leaf(targetWindowID)
                let children = edge.sourceComesFirst
                    ? [sourceLeaf, targetLeaf]
                    : [targetLeaf, sourceLeaf]
                let boundaryID = stableBranchID(
                    first: children[0].windowIDs[0],
                    second: children[1].windowIDs[0]
                )
                return (.partition(BentoPartition(
                    id: boundaryID,
                    axis: axis,
                    children: children,
                    boundaryIDs: [boundaryID]
                )), true)
            case .vacant:
                return (node, false)
            case var .partition(partition):
                if partition.axis == axis,
                   let targetIndex = directLeafIndex(targetWindowID, in: partition.children) {
                    let insertionIndex = edge.sourceComesFirst ? targetIndex : targetIndex + 1
                    let isBalanced = partition.lockedBoundaryIDs.isEmpty
                        && (partition.ratios.max() ?? 0) - (partition.ratios.min() ?? 0) <= 0.05
                    if isBalanced {
                        partition.ratios = Array(
                            repeating: 1 / Double(partition.children.count + 1),
                            count: partition.children.count
                        )
                        partition.ratios.insert(1 / Double(partition.children.count + 1), at: insertionIndex)
                    } else {
                        let targetShare = partition.ratios[targetIndex] / 2
                        partition.ratios[targetIndex] = targetShare
                        partition.ratios.insert(targetShare, at: insertionIndex)
                    }
                    partition.children.insert(.leaf(sourceWindowID), at: insertionIndex)
                    let adjacentIndex = edge.sourceComesFirst
                        ? min(partition.children.count - 1, insertionIndex + 1)
                        : max(0, insertionIndex - 1)
                    let leftIndex = min(insertionIndex, adjacentIndex)
                    let rightIndex = max(insertionIndex, adjacentIndex)
                    let leftID = partition.children[leftIndex].windowIDs.first ?? sourceWindowID
                    let rightID = partition.children[rightIndex].windowIDs.first ?? sourceWindowID
                    let newBoundaryID = stableBranchID(first: leftID, second: rightID)
                    let newBoundaryIndex = edge.sourceComesFirst
                        ? insertionIndex
                        : max(0, insertionIndex - 1)
                    partition.boundaryIDs.insert(
                        newBoundaryID,
                        at: min(newBoundaryIndex, partition.boundaryIDs.count)
                    )
                    return (.partition(BentoPartition(
                        id: partition.id,
                        axis: partition.axis,
                        children: partition.children,
                        ratios: partition.ratios,
                        boundaryIDs: partition.boundaryIDs,
                        lockedBoundaryIDs: partition.lockedBoundaryIDs
                    )), true)
                }
                for index in partition.children.indices where
                    partition.children[index].contains(windowID: targetWindowID) {
                    let result = insertBesideTarget(in: partition.children[index])
                    if result.changed {
                        partition.children[index] = result.node
                        return (.partition(partition), true)
                    }
                }
                return (.partition(partition), false)
            }
        }

        if let root {
            let reordered = reorderSiblings(in: root)
            if reordered.changed {
                self.root = reordered.node
                floatingWindowIDs.remove(sourceWindowID)
                return true
            }
        }

        remove(sourceWindowID)
        guard let root, root.contains(windowID: targetWindowID) else { return false }
        let inserted = insertBesideTarget(in: root)
        guard inserted.changed else { return false }
        self.root = inserted.node
        floatingWindowIDs.remove(sourceWindowID)
        return true
    }

    /// Learns unlocked split weights from user-adjusted window frames.
    public mutating func updateWeights(from currentFrames: [WindowID: BTRect], in bounds: BTRect) {
        guard let root else { return }
        func update(_ node: BentoNode, rect: BTRect) -> BentoNode {
            switch node {
            case .leaf, .vacant: return node
            case var .partition(partition):
                if partition.lockedBoundaryIDs.isEmpty {
                    let measured = partition.children.map { child -> Double in
                        let childFrames = child.windowIDs.compactMap { currentFrames[$0] }
                        guard let first = childFrames.first else { return 0 }
                        let minimum = childFrames.dropFirst().reduce(
                            partition.axis == .vertical ? first.minX : first.minY
                        ) { min($0, partition.axis == .vertical ? $1.minX : $1.minY) }
                        let maximum = childFrames.dropFirst().reduce(
                            partition.axis == .vertical ? first.maxX : first.maxY
                        ) { max($0, partition.axis == .vertical ? $1.maxX : $1.maxY) }
                        return max(0, maximum - minimum)
                    }
                    let total = measured.reduce(0, +)
                    if total > 0 { partition.ratios = measured.map { $0 / total } }
                }
                let rects = partitionChildRects(partition, in: rect)
                for index in partition.children.indices {
                    partition.children[index] = update(partition.children[index], rect: rects[index])
                }
                return .partition(partition)
            }
        }
        self.root = update(root, rect: bounds)
    }

    /// Adaptive window requests, with pane edges snapped before content insets and clamping.
    public func placements(in bounds: BTRect, constraints: [WindowID: WindowConstraints] = [:]) -> [Placement] {
        guard let root else { return [] }
        return frames(for: root, in: bounds)
            .map { id, frame in
                Placement(
                    windowID: id,
                    frame: metrics.contentFrame(forPane: frame.snappedToWholePoints())
                        .clamped(to: bounds, minimumSize: constraints[id]?.minimumSize ?? .zero)
                )
            }
            .sorted { $0.windowID < $1.windowID }
    }

    /// Whole-point window areas. Tabbed requests and reference geometry use this projection.
    public func contentFrames(in bounds: BTRect) -> [WindowID: BTRect] {
        paneFrames(in: bounds).mapValues { metrics.windowFrame(forPane: $0) }
    }

    /// Full pane frames of occupied leaves, including any content reserve.
    public func paneFrames(in bounds: BTRect) -> [WindowID: BTRect] {
        guard let root else { return [:] }
        return frames(for: root, in: bounds)
    }

    public func vacantFrames(in bounds: BTRect) -> [UUID: BTRect] {
        guard let root else { return [:] }
        return vacantFrames(for: root, in: bounds)
    }

    private func frames(for node: BentoNode, in rect: BTRect) -> [WindowID: BTRect] {
        switch node {
        case let .leaf(id): return [id: rect]
        case .vacant: return [:]
        case let .partition(partition):
            return zip(partition.children, partitionChildRects(partition, in: rect)).reduce(into: [:]) { output, pair in
                output.merge(frames(for: pair.0, in: pair.1)) { first, _ in first }
            }
        }
    }

    private func replacingLeaf(_ id: WindowID, in node: BentoNode, transform: (BTRect) -> BentoNode, bounds: BTRect) -> BentoNode {
        func replace(_ node: BentoNode, rect: BTRect) -> BentoNode {
            switch node {
            case let .leaf(candidate): return candidate == id ? transform(rect) : node
            case .vacant: return node
            case var .partition(partition):
                let rects = partitionChildRects(partition, in: rect)
                for index in partition.children.indices {
                    partition.children[index] = replace(partition.children[index], rect: rects[index])
                }
                return Self.normalized(.partition(partition))
            }
        }
        return replace(node, rect: bounds)
    }

    private func replacingVacant(_ id: UUID, in node: BentoNode, with replacement: BentoNode) -> BentoNode {
        switch node {
        case .leaf: return node
        case let .vacant(candidate): return candidate == id ? replacement : node
        case var .partition(partition):
            partition.children = partition.children.map { replacingVacant(id, in: $0, with: replacement) }
            return Self.normalized(.partition(partition))
        }
    }

    private func vacantFrames(for node: BentoNode, in rect: BTRect) -> [UUID: BTRect] {
        switch node {
        case .leaf: return [:]
        case let .vacant(id): return [id: rect]
        case let .partition(partition):
            return zip(partition.children, partitionChildRects(partition, in: rect)).reduce(into: [:]) { output, pair in
                output.merge(vacantFrames(for: pair.0, in: pair.1)) { first, _ in first }
            }
        }
    }

    private func removing(_ id: WindowID, from node: BentoNode) -> BentoNode? {
        pruning(node) { $0 == .leaf(id) }
    }

    /// Drops the leaves `removes` matches. A partition left with one child
    /// becomes that child. A removed child's share goes to the kept children
    /// between the same locked dividers, in proportion to their sizes, so a
    /// locked divider stays where it is and keeps its lock.
    private func pruning(_ node: BentoNode, removes: (BentoNode) -> Bool) -> BentoNode? {
        switch node {
        case .leaf, .vacant: return removes(node) ? nil : node
        case let .partition(partition):
            var kept: [(index: Int, child: BentoNode)] = []
            for index in partition.children.indices {
                guard let child = pruning(partition.children[index], removes: removes) else { continue }
                kept.append((index, child))
            }
            guard !kept.isEmpty else { return nil }
            if kept.count == 1 { return kept[0].child }
            let keptIndices = Set(kept.map(\.index))
            let lockedIndices = partition.boundaryIDs.indices.filter {
                partition.lockedBoundaryIDs.contains(partition.boundaryIDs[$0])
            }
            var ratios = partition.ratios
            for removed in partition.children.indices where !keptIndices.contains(removed) {
                let start = lockedIndices.last { $0 < removed }.map { $0 + 1 } ?? 0
                let end = lockedIndices.first { $0 >= removed }.map { $0 + 1 } ?? partition.children.count
                let heirs = (start..<end).filter(keptIndices.contains)
                let total = heirs.reduce(0) { $0 + partition.ratios[$1] }
                // Without a kept child in its run, the share is spread over
                // every kept child when the ratios are normalized.
                guard total > 0 else { continue }
                for heir in heirs { ratios[heir] += partition.ratios[removed] * partition.ratios[heir] / total }
            }
            // Children that become neighbours keep a locked divider between
            // them if there was one, else the left child's divider.
            let boundaryIDs = zip(kept, kept.dropFirst()).map { pair in
                let spanned = partition.boundaryIDs[pair.0.index..<min(pair.1.index, partition.boundaryIDs.count)]
                return spanned.first { partition.lockedBoundaryIDs.contains($0) }
                    ?? partition.boundaryIDs[min(pair.0.index, partition.boundaryIDs.count - 1)]
            }
            return Self.normalized(.partition(BentoPartition(
                id: partition.id,
                axis: partition.axis,
                children: kept.map(\.child),
                ratios: kept.map { ratios[$0.index] },
                boundaryIDs: boundaryIDs,
                lockedBoundaryIDs: partition.lockedBoundaryIDs.intersection(boundaryIDs)
            )))
        }
    }

    private func swapping(_ first: WindowID, _ second: WindowID, in node: BentoNode) -> BentoNode {
        switch node {
        case let .leaf(id):
            if id == first { return .leaf(second) }
            if id == second { return .leaf(first) }
            return node
        case .vacant:
            return node
        case var .partition(partition):
            partition.children = partition.children.map { swapping(first, second, in: $0) }
            return .partition(partition)
        }
    }

    func partitionChildRects(_ partition: BentoPartition, in rect: BTRect) -> [BTRect] {
        let gap = metrics.paneGap
        let extent = partition.axis == .vertical ? rect.size.width : rect.size.height
        let usable = max(0, extent - gap * Double(partition.children.count - 1))
        var cursor = partition.axis == .vertical ? rect.minX : rect.minY
        return partition.children.indices.map { index in
            let childExtent = index == partition.children.count - 1
                ? (partition.axis == .vertical ? rect.maxX : rect.maxY) - cursor
                : usable * partition.ratios[index]
            let child: BTRect = if partition.axis == .vertical {
                BTRect(x: cursor, y: rect.minY, width: max(0, childExtent), height: rect.size.height)
            } else {
                BTRect(x: rect.minX, y: cursor, width: rect.size.width, height: max(0, childExtent))
            }
            cursor += childExtent + gap
            return child
        }
    }

    private func disruptionScore(candidateFrames: [WindowID: BTRect], currentFrames: [WindowID: BTRect], excluding newWindow: WindowID, bounds: BTRect) -> Double {
        candidateFrames.reduce(0) { score, entry in
            guard entry.key != newWindow, let old = currentFrames[entry.key] else { return score }
            let next = entry.value
            let movement = pow(next.midX - old.midX, 2) + pow(next.midY - old.midY, 2)
            let areaChange = abs(next.area - old.area)
            return score + movement / max(1, bounds.area) + areaChange / max(1, bounds.area)
        }
    }

    private func stableBranchID(first: WindowID, second: WindowID) -> UUID {
        stableUUID(first.rawValue + "\u{0}" + second.rawValue)
    }

    /// Returns the tree with every repeated boundary identifier replaced.
    ///
    /// A boundary identifier is derived from the window pair it separates, so
    /// two dividers in one tree can be handed the same identifier: moving a
    /// window back beside a pane it already neighboured recreates a pair, and
    /// removing a window keeps the surviving identifiers while a new split
    /// re-derives one. Every lookup resolves a boundary with
    /// `firstIndex(of:)`, so a repeat would make one drag move the other
    /// divider. The first occurrence keeps the derived identifier and each
    /// repeat gets a distinct identifier derived from it, which keeps the
    /// result stable across recomputation. A lock follows its boundary.
    static func withDistinctBoundaryIDs(_ node: BentoNode) -> BentoNode {
        var used: Set<UUID> = []

        func visit(_ node: BentoNode) -> BentoNode {
            guard case var .partition(partition) = node else { return node }
            var boundaryIDs: [UUID] = []
            var locked: Set<UUID> = []
            for id in partition.boundaryIDs {
                var candidate = id
                var occurrence = 0
                while !used.insert(candidate).inserted {
                    occurrence += 1
                    candidate = stableUUID("\(id.uuidString)\u{0}repeat\(occurrence)")
                }
                boundaryIDs.append(candidate)
                if partition.lockedBoundaryIDs.contains(id) {
                    locked.insert(candidate)
                }
            }
            partition.boundaryIDs = boundaryIDs
            partition.lockedBoundaryIDs = locked
            partition.children = partition.children.map(visit)
            return .partition(partition)
        }

        return visit(node)
    }

    public static func normalized(_ node: BentoNode) -> BentoNode {
        switch node {
        case .leaf, .vacant:
            return node
        case var .partition(partition):
            partition.children = partition.children.map(normalized)
            var children: [BentoNode] = []
            var ratios: [Double] = []
            var boundaryIDs: [UUID] = []
            var locked: Set<UUID> = []

            for index in partition.children.indices {
                let child = partition.children[index]
                let parentRatio = partition.ratios[index]
                if case let .partition(nested) = child, nested.axis == partition.axis {
                    children.append(contentsOf: nested.children)
                    ratios.append(contentsOf: nested.ratios.map { $0 * parentRatio })
                    boundaryIDs.append(contentsOf: nested.boundaryIDs)
                    locked.formUnion(nested.lockedBoundaryIDs)
                } else {
                    children.append(child)
                    ratios.append(parentRatio)
                }
                if index < partition.children.count - 1 {
                    boundaryIDs.append(partition.boundaryIDs[index])
                    if partition.lockedBoundaryIDs.contains(partition.boundaryIDs[index]) {
                        locked.insert(partition.boundaryIDs[index])
                    }
                }
            }
            return .partition(BentoPartition(
                id: partition.id,
                axis: partition.axis,
                children: children,
                ratios: ratios,
                boundaryIDs: boundaryIDs,
                lockedBoundaryIDs: locked
            ))
        }
    }

}

public struct BentoBranchDescriptor: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var axis: SplitAxis
    public var weight: Double
    public var isLocked: Bool
    public var depth: Int

    public init(id: UUID, axis: SplitAxis, weight: Double, isLocked: Bool, depth: Int) {
        self.id = id
        self.axis = axis
        self.weight = weight
        self.isLocked = isLocked
        self.depth = depth
    }
}

public struct BentoLayoutEngine: Sendable {
    public var state: BentoLayoutState

    public init(state: BentoLayoutState) { self.state = state }

    public func placements(for windows: [WindowSnapshot], in display: DisplaySnapshot) -> [Placement] {
        let eligible = windows.filter { $0.isEligible && !$0.isFloating && $0.displayID == display.id }
        let ids = Set(eligible.map(\.id))
        let constraints = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0.constraints) })
        return state.placements(in: display.visibleFrame, constraints: constraints).filter { ids.contains($0.windowID) }
    }
}
