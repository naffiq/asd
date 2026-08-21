import Foundation

/// Something that can sit under another of its own kind — a note nested in a note.
///
/// The protocol is deliberately tiny: the tree-building below has to work on records this target
/// is not allowed to know about, and everything it needs is an identity and a parent.
public protocol HierarchyItem: Identifiable, Sendable {
    var id: String { get }
    var parentID: String? { get }
}

/// One node of a built tree.
public struct HierarchyNode<Item: HierarchyItem>: Identifiable, Sendable {
    public let item: Item
    public let children: [HierarchyNode<Item>]
    /// How far down the node sits, for indentation. Roots are 0.
    public let depth: Int

    public var id: String { item.id }

    public init(item: Item, children: [HierarchyNode<Item>], depth: Int) {
        self.item = item
        self.children = children
        self.depth = depth
    }

    /// What SwiftUI's `List(_:children:)` wants: nil, not an empty array, or every leaf grows a
    /// disclosure triangle that opens onto nothing.
    public var outlineChildren: [HierarchyNode<Item>]? {
        children.isEmpty ? nil : children
    }

    /// This node and everything under it, depth-first — the order an outline draws.
    public var flattened: [HierarchyNode<Item>] {
        [self] + children.flatMap(\.flattened)
    }
}

extension HierarchyNode: Equatable where Item: Equatable {}

public enum Hierarchy {

    /// Builds the forest, keeping `items` order among siblings.
    ///
    /// An item whose parent is missing, or which is a member of a parent cycle, is attached at
    /// the root instead of being dropped. A row that exists but is invisible is the worst outcome
    /// here: the user cannot fix what the app will not draw.
    public static func build<Item: HierarchyItem>(_ items: [Item]) -> [HierarchyNode<Item>] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var childrenOf: [String: [Item]] = [:]
        var roots: [Item] = []
        for item in items {
            if let parentID = item.parentID,
               byID[parentID] != nil,
               !isInCycle(item, byID) {
                childrenOf[parentID, default: []].append(item)
            } else {
                roots.append(item)
            }
        }

        return roots.map { node(for: $0, childrenOf: childrenOf, depth: 0) }
    }

    /// The whole subtree under `id`, not counting `id` itself.
    public static func descendants<Item: HierarchyItem>(
        of id: String,
        in items: [Item]
    ) -> Set<String> {
        var childrenOf: [String: [String]] = [:]
        for item in items {
            guard let parentID = item.parentID else { continue }
            childrenOf[parentID, default: []].append(item.id)
        }

        var found: Set<String> = []
        var pending = childrenOf[id] ?? []
        while let next = pending.popLast() {
            // A cycle in the stored rows would loop forever without this.
            guard found.insert(next).inserted else { continue }
            pending += childrenOf[next] ?? []
        }
        return found
    }

    /// Whether `id` may be moved under `newParentID`.
    ///
    /// Moving a note under its own descendant detaches the whole branch: the rows survive, the
    /// tree loses them, and nothing in the UI can reach them again. Rejected at the seam rather
    /// than repaired later.
    public static func canReparent<Item: HierarchyItem>(
        _ id: String,
        under newParentID: String?,
        in items: [Item]
    ) -> Bool {
        guard let newParentID else { return true }
        guard newParentID != id else { return false }
        guard items.contains(where: { $0.id == newParentID }) else { return false }
        return !descendants(of: id, in: items).contains(newParentID)
    }

    // MARK: - Internals

    private static func node<Item: HierarchyItem>(
        for item: Item,
        childrenOf: [String: [Item]],
        depth: Int
    ) -> HierarchyNode<Item> {
        // Safe from recursing forever: cycle members were rooted above, and an edge only exists
        // when its child is cycle-free, so what is left cannot close a loop.
        HierarchyNode(
            item: item,
            children: (childrenOf[item.id] ?? []).map {
                node(for: $0, childrenOf: childrenOf, depth: depth + 1)
            },
            depth: depth
        )
    }

    /// Whether `item` is *a member of* a cycle, rather than merely sitting under one.
    ///
    /// The distinction matters: a member has to be rooted, but a child of a member still hangs
    /// off it normally. Treating both alike flattens whole branches for one bad row above them.
    private static func isInCycle<Item: HierarchyItem>(
        _ item: Item,
        _ byID: [String: Item]
    ) -> Bool {
        var seen: Set<String> = []
        var current = item.parentID
        while let id = current, let parent = byID[id] {
            if id == item.id { return true }
            // A cycle further up that this item is not part of. Stop walking; it is not ours.
            guard seen.insert(id).inserted else { return false }
            current = parent.parentID
        }
        return false
    }
}
