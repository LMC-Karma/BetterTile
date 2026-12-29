// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

extension SavedLayoutDocument {
    /// The layout without these positions. The panes beside them take the room.
    public func removing(_ gone: Set<String>) -> Self {
        guard !gone.isEmpty else { return self }
        var result = self
        result.slots.removeAll { gone.contains($0.id) }
        result.windows.removeAll { gone.contains($0.slot) }
        result.floats.removeAll { gone.contains($0.slot) }
        result.groups = groups.compactMap { group in
            let left = group.slots.filter { !gone.contains($0) }
            // A pane that was saved empty stays.
            guard !left.isEmpty || group.slots.isEmpty else { return nil }
            return .init(id: group.id, slots: left, selected: group.selected.flatMap { left.contains($0) ? $0 : nil } ?? left.first)
        }
        let emptied = Set(groups.map(\.id)).subtracting(result.groups.map(\.id))
        result.layout = layout.map { $0.removing(gone, groups: emptied) ?? .empty }
        return result
    }
}

private extension SavedLayoutNode {
    func removing(_ slots: Set<String>, groups: Set<String>) -> Self? {
        switch self {
        case let .slot(id): return slots.contains(id) ? nil : self
        case let .group(id): return groups.contains(id) ? nil : self
        case .empty: return self
        case let .split(axis, ratios, children):
            var parts: [(share: Double, node: Self)] = []
            for (ratio, child) in zip(ratios, children) {
                guard let child = child.removing(slots, groups: groups) else { continue }
                if case let .split(inner, shares, nested) = child, inner == axis {
                    // One split never holds another split of the same direction.
                    parts += zip(shares, nested).map { (ratio * $0, $1) }
                } else {
                    parts.append((ratio, child))
                }
            }
            guard parts.count > 1 else { return parts.first?.node }
            let total = parts.reduce(0) { $0 + $1.share }
            return .split(axis: axis, ratios: parts.map { $0.share / total }, children: parts.map(\.node))
        }
    }
}
