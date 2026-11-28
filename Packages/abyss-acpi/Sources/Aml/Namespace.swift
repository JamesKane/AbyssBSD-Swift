// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/aml/src/namespace.rs (9a63d8e).
//
// The ACPI namespace (ACPI 6.5 §5.3): a tree of named objects.
//
// Nodes live in an arena and are named by `NodeId`, an index plus a
// generation, so an id kept after its node was deleted (a method's
// temporary objects are deleted when it returns) is detected rather than
// aliasing a new node. Children keep definition order, which is the order
// enumeration reports them in.
//
// Behavior reference: `sys/contrib/dev/acpica/components/namespace/nsaccess.c`,
// `nssearch.c` (observable lookup rules).
//
// Differences from Rust:
// - Rust's `Arc<[u8]>` (a method's table bytes, a field's `Connection` descriptor) is
//   `SharedBytes` (docs/design/SHARED.md). `Method` and `FieldUnit` hold one, so they are
//   `~Copyable` with `clone()` (`Arc::clone`); a table's bytes are freed with the last method
//   that holds them, as in Rust.
// - Nothing borrows a node out of the arena for long: `get`/`get_mut`/`object` become the
//   closure forms `withNode`, `withNodeMut`, `withObject`, `withObjectMut`, and `children`
//   is `childCount`, `child(_:at:)` and `withChildren` (which lends the children's `Span`
//   without copying; a dead id has no children, as Rust's `&[]`). A freed slot keeps its
//   `Node` value (reset to an empty scope) and an `alive` flag instead of an `Option<Node>`.
// - Rust's derived `Clone` on `Object` and its members is `clone()` where an `Object` is
//   `~Copyable` (a `Name` holds a `Value`, a buffer field a `Location`); the other records
//   stay copyable. `Debug` is dropped (nothing prints a node).
// - `walk` returns a `UniqueArray<NodeId>`. `path` returns an `AmlPath`. `remove`'s
//   `retain` is `removeAll(where:)`.
// - `slots` and every node's `children` are `Alloc.TryArray` (ALLOC.md §3): Rust's
//   `try_reserve(1).map_err(|_| NoMemory)` is `reserve(1)` then `append`, so `add` throws
//   `noMemory`. Rust reserved `children` after it had pushed the slot, which leaves a stray
//   slot on failure; `add` reserves `children` (and `slots`) before it changes anything, so a
//   failed `add` leaves the namespace unchanged. The `u32::try_from(slots.len())` check is kept.

import Alloc
import Shared

/// Identifies a namespace node.
public struct NodeId: Sendable, Hashable, Comparable, BitwiseCopyable {
    var index: UInt32
    var generation: UInt32

    init(index: UInt32, generation: UInt32) {
        self.index = index
        self.generation = generation
    }

    public static func < (a: NodeId, b: NodeId) -> Bool {
        a.index != b.index ? a.index < b.index : a.generation < b.generation
    }
}

/// A control method's body.
struct Method: ~Copyable {
    var data: SharedBytes
    var start: Int
    var end: Int
    var args: UInt8
    var serialized: Bool
    var syncLevel: UInt8

    /// Rust's `.clone()`: another handle on the same bytes.
    func clone() -> Method {
        Method(data: data.clone(), start: start, end: end, args: args, serialized: serialized, syncLevel: syncLevel)
    }
}

/// Methods the interpreter implements itself.
enum Native: Sendable, Equatable, BitwiseCopyable {
    /// `\_OSI`.
    case osi
}

/// A mutex (`Mutex` or `\_GL`).
struct MutexObj: Sendable, Equatable, BitwiseCopyable {
    var syncLevel: UInt8
    /// Acquisitions not yet released (recursive acquisition by the single
    /// thread of execution is allowed).
    var depth: UInt32
    /// The global lock, which is also acquired from the host.
    var global: Bool
}

/// An operation region.
struct Region: Sendable, Equatable, BitwiseCopyable {
    var space: RegionSpace
    var base: UInt64
    var len: UInt64
    /// The PCI address of a `PCI_Config` or `PciBarTarget` region, found on
    /// first access.
    var pci: PciAddress?
}

/// How a field unit's update rule treats bits outside the field.
enum UpdateRule: Sendable, Equatable, BitwiseCopyable {
    case preserve
    case writeAsOnes
    case writeAsZeros
}

/// Field access types (ACPI 6.5 §19.6.48).
enum AccessType: Sendable, Equatable, BitwiseCopyable {
    case any
    case byte
    case word
    case dWord
    case qWord
    case buffer
}

/// What a field unit is a window onto.
enum FieldKind: Sendable, Equatable, BitwiseCopyable {
    case region(NodeId)
    case index(index: NodeId, data: NodeId)
    case bank(region: NodeId, bank: NodeId, value: UInt64)
}

/// A field unit.
struct FieldUnit: ~Copyable {
    var kind: FieldKind
    var bitOffset: UInt64
    var bitLen: UInt64
    var access: AccessType
    /// Access attribute byte (`AccessAs`), for buffer-protocol spaces.
    var attrib: UInt8
    /// Access length for `AttribBytes`, `AttribRawBytes`,
    /// `AttribRawProcessBytes`.
    var accessLen: UInt8
    var lock: Bool
    var update: UpdateRule
    /// The `Connection` resource descriptor in effect.
    var connection: SharedBytes?

    /// Rust's `.clone()`.
    func clone() -> FieldUnit {
        FieldUnit(kind: kind, bitOffset: bitOffset, bitLen: bitLen, access: access, attrib: attrib,
                  accessLen: accessLen, lock: lock, update: update, connection: connection.clone())
    }
}

/// A buffer field (`CreateXxxField`).
struct BufferField: ~Copyable {
    var source: Location
    var bitOffset: UInt64
    var bitLen: UInt64

    func clone() -> BufferField {
        BufferField(source: source.clone(), bitOffset: bitOffset, bitLen: bitLen)
    }
}

/// What a node holds.
enum Object: ~Copyable {
    /// A plain scope (the root, `\_GPE`, `\_PR`, `\_TZ`, `\_SI`).
    case scope
    /// A named data value (`Name`).
    case name(Value)
    case device
    case processor(id: UInt8, pblk: UInt32, pblkLen: UInt8)
    case powerResource(systemLevel: UInt8, resourceOrder: UInt16)
    case thermalZone
    case method(Method)
    case native(Native, UInt8)
    case mutex(MutexObj)
    case event(UInt64)
    case region(Region)
    case field(FieldUnit)
    case bufferField(BufferField)
    case alias(NodeId)
    /// Declared by `External` but not (yet) defined.
    case external(UInt8, UInt8)

    /// Rust's `.clone()`.
    func clone() -> Object {
        switch self {
        case .scope: return .scope
        case .name(let v): return .name(v.clone())
        case .device: return .device
        case .processor(let id, let pblk, let len): return .processor(id: id, pblk: pblk, pblkLen: len)
        case .powerResource(let l, let o): return .powerResource(systemLevel: l, resourceOrder: o)
        case .thermalZone: return .thermalZone
        case .method(let m): return .method(m.clone())
        case .native(let n, let a): return .native(n, a)
        case .mutex(let m): return .mutex(m)
        case .event(let e): return .event(e)
        case .region(let r): return .region(r)
        case .field(let f): return .field(f.clone())
        case .bufferField(let b): return .bufferField(b.clone())
        case .alias(let n): return .alias(n)
        case .external(let t, let a): return .external(t, a)
        }
    }

    var objectType: ObjectType {
        switch self {
        case .scope: return .uninitialized
        case .alias: return .uninitialized
        case .external(let t, _): return ObjectType(rawValue: t) ?? .uninitialized
        case .name(let v): return v.objectType
        case .device: return .device
        case .processor: return .processor
        case .powerResource: return .powerResource
        case .thermalZone: return .thermalZone
        case .method: return .method
        case .native: return .method
        case .mutex: return .mutex
        case .event: return .event
        case .region: return .region
        case .field: return .fieldUnit
        case .bufferField: return .bufferField
        }
    }

    /// Arguments a method invocation of this object takes, or `nil` if it
    /// is not invocable.
    var methodArgs: UInt8? {
        switch self {
        case .method(let m): return m.args
        case .native(_, let n): return n
        case .external(8, let n): return n
        default: return nil
        }
    }
}

/// A namespace node.
struct Node: ~Copyable {
    var name: NameSeg
    var parent: NodeId?
    var children: TryArray<NodeId>
    var object: Object
}

struct Slot: ~Copyable {
    var generation: UInt32
    var alive: Bool
    var node: Node
}

/// The namespace tree.
struct Namespace: ~Copyable {
    private var slots: TryArray<Slot>
    private var free: UniqueArray<UInt32>
    private var live: Int

    static var maxAliasChain: Int { 16 }

    init() {
        let root = Node(name: .root, parent: nil, children: TryArray(), object: .scope)
        slots = TryArray()
        // `vec![root]` is infallible in Rust: allocation failure traps here.
        do { try slots.reserve(1) } catch { fatalError("Namespace: out of memory") }
        slots.append(Slot(generation: 0, alive: true, node: root))
        free = UniqueArray()
        live = 1
    }

    static var root: NodeId { NodeId(index: 0, generation: 0) }

    /// Number of live nodes, the root included.
    var count: Int { live }

    // MARK: Access

    /// The slot index of a live node.
    private func slotIndex(_ id: NodeId) -> Int? {
        let i = Int(id.index)
        let s = slots.span
        if i >= s.count || s[i].generation != id.generation || !s[i].alive { return nil }
        return i
    }

    /// True if `id` names a live node.
    func contains(_ id: NodeId) -> Bool { slotIndex(id) != nil }

    /// Calls `body` with the node, as `get`; `nil` if `id` is not live.
    func withNode<R>(_ id: NodeId, _ body: (borrowing Node) -> R) -> R? {
        guard let i = slotIndex(id) else { return nil }
        return slots.withElement(at: i) { (s: borrowing Slot) -> R in body(s.node) }
    }

    /// Calls `body` with the node to change it, as `get_mut`; `nil` if `id` is not live.
    mutating func withNodeMut<R>(_ id: NodeId, _ body: (inout Node) -> R) -> R? {
        guard let i = slotIndex(id) else { return nil }
        return slots.updateElement(at: i) { (s: inout Slot) -> R in body(&s.node) }
    }

    /// Calls `body` with the node's object, as `object`; `nil` if `id` is not live.
    func withObject<R>(_ id: NodeId, _ body: (borrowing Object) -> R) -> R? {
        guard let i = slotIndex(id) else { return nil }
        return slots.withElement(at: i) { (s: borrowing Slot) -> R in body(s.node.object) }
    }

    /// Calls `body` with the node's object to change it; `nil` if `id` is not live.
    mutating func withObjectMut<R>(_ id: NodeId, _ body: (inout Object) -> R) -> R? {
        guard let i = slotIndex(id) else { return nil }
        return slots.updateElement(at: i) { (s: inout Slot) -> R in body(&s.node.object) }
    }

    func parent(_ id: NodeId) -> NodeId? {
        guard let i = slotIndex(id) else { return nil }
        return slots.span[i].node.parent
    }

    /// The node's own segment, `nil` if `id` is not live.
    func nodeName(_ id: NodeId) -> NameSeg? {
        guard let i = slotIndex(id) else { return nil }
        return slots.span[i].node.name
    }

    func child(_ parent: NodeId, _ name: NameSeg) -> NodeId? {
        guard let p = slotIndex(parent) else { return nil }
        var k = 0
        while k < slots.span[p].node.children.count {
            let c = slots.span[p].node.children[k]
            if let ci = slotIndex(c), slots.span[ci].node.name == name { return c }
            k += 1
        }
        return nil
    }

    /// The number of children; 0 if `id` is not live.
    func childCount(_ id: NodeId) -> Int {
        guard let i = slotIndex(id) else { return 0 }
        return slots.span[i].node.children.count
    }

    /// The `k`th child in definition order, `0 <= k < childCount(id)`.
    func child(_ id: NodeId, at k: Int) -> NodeId? {
        guard let i = slotIndex(id), k >= 0, k < slots.span[i].node.children.count else { return nil }
        return slots.span[i].node.children[k]
    }

    /// Calls `body` with the children in definition order (empty if `id` is not live).
    /// Borrows the children in place; nothing is copied or allocated.
    func withChildren<R>(_ id: NodeId, _ body: (Span<NodeId>) -> R) -> R {
        guard let i = slotIndex(id) else { return body(Span()) }
        return body(slots.span[i].node.children.span)
    }

    /// Adds a child. Fails if the name exists, unless the existing node is
    /// an `External` placeholder, which the definition replaces.
    mutating func add(_ parent: NodeId, _ name: NameSeg, _ object: consuming Object) throws(AmlError) -> NodeId {
        if let existing = child(parent, name) {
            guard let ei = slotIndex(existing) else { throw .internal }
            let placeholder = slots.withElement(at: ei) { (s: borrowing Slot) -> Bool in
                switch s.node.object {
                case .external: return true
                default: return false
                }
            }
            if placeholder {
                var all = slots.mutableSpan
                all[ei].node.object = object
                return existing
            }
            throw .alreadyExists
        }
        guard let pi = slotIndex(parent) else { throw .notFound }
        // Reserve before changing anything (see the header): a failed `add` changes nothing.
        do { try slots.updateElement(at: pi) { (s: inout Slot) throws(AllocError) in try s.node.children.reserve(1) } }
        catch { throw .noMemory }
        let reused = free.popLast()
        if reused == nil {
            guard UInt32(exactly: slots.count) != nil else { throw .noMemory }
            do { try slots.reserve(1) } catch { throw .noMemory }
        }
        let node = Node(name: name, parent: parent, children: TryArray(), object: object)
        let id: NodeId
        if let index = reused {
            let i = Int(index)
            if i >= slots.count { throw .internal }
            let generation = slots.span[i].generation
            var all = slots.mutableSpan
            all[i].node = node
            all[i].alive = true
            id = NodeId(index: index, generation: generation)
        } else {
            id = NodeId(index: UInt32(slots.count), generation: 0)
            slots.append(Slot(generation: 0, alive: true, node: node))
        }
        slots.updateElement(at: pi) { (s: inout Slot) in s.node.children.append(id) }
        live += 1
        return id
    }

    /// Deletes a node and its subtree. The root cannot be deleted.
    mutating func remove(_ id: NodeId) {
        guard let i = slotIndex(id), let parent = slots.span[i].node.parent else { return }
        if let pi = slotIndex(parent) {
            // `children.retain(|&c| c != id)`
            slots.updateElement(at: pi) { (s: inout Slot) in s.node.children.removeAll(where: { $0 == id }) }
        }
        var stack = UniqueArray<NodeId>()
        stack.append(id)
        while let n = stack.popLast() {
            guard let si = slotIndex(n) else { continue }
            var k = 0
            while k < slots.span[si].node.children.count {
                stack.append(slots.span[si].node.children[k])
                k += 1
            }
            // Overwriting the object drops it: a method's `SharedBytes` handle goes with it.
            var all = slots.mutableSpan
            all[si].node.children.removeAll()
            all[si].node.object = .scope
            all[si].node.parent = nil
            all[si].alive = false
            all[si].generation = all[si].generation &+ 1
            free.append(n.index)
            live -= 1
        }
    }

    /// Follows aliases to the object they name.
    func follow(_ start: NodeId) -> NodeId? {
        var id = start
        var step = 0
        while step < Namespace.maxAliasChain {
            guard let i = slotIndex(id) else { return nil }
            switch slots.span[i].node.object {
            case .alias(let t): id = t
            default: return id
            }
            step += 1
        }
        return nil
    }

    /// The node a name's anchor and leading segments lead to, without the
    /// search rule. Returns the scope that would contain the last segment.
    private func walkPrefix(_ scope: NodeId, _ name: borrowing NameString, skipLast: Bool) -> NodeId? {
        var at: NodeId
        switch name.anchor {
        case .root: at = Namespace.root
        case .relative(let up):
            at = scope
            var k: UInt16 = 0
            while k < up {
                guard let p = parent(at) else { return nil }
                at = p
                k += 1
            }
        }
        let n = skipLast ? max(name.segs.count - 1, 0) : name.segs.count
        var k = 0
        while k < n {
            guard let c = child(at, name.segs[k]) else { return nil }
            guard let f = follow(c) else { return nil }
            at = f
            k += 1
        }
        return at
    }

    /// Resolves a name from `scope` (ACPI 6.5 §5.3): absolute and prefixed
    /// names directly, and a single bare segment by searching `scope` and
    /// then each enclosing scope up to the root. Aliases are followed.
    func resolve(_ scope: NodeId, _ name: borrowing NameString) -> NodeId? {
        if name.usesSearchRules {
            let seg = name.segs[0]
            var at: NodeId? = scope
            while let s = at {
                if let c = child(s, seg) { return follow(c) }
                at = parent(s)
            }
            return nil
        }
        return walkPrefix(scope, name, skipLast: false)
    }

    /// The parent scope and final segment for creating `name` in `scope`.
    /// The parent must exist; no search rule applies.
    func creationTarget(_ scope: NodeId, _ name: borrowing NameString) throws(AmlError) -> (NodeId, NameSeg) {
        if name.segs.count == 0 { throw .invalidName }
        let last = name.segs[name.segs.count - 1]
        guard let parent = walkPrefix(scope, name, skipLast: true) else { throw .notFound }
        return (parent, last)
    }

    /// Resolves an absolute path.
    func lookup(_ path: borrowing AmlPath) -> NodeId? {
        var at = Namespace.root
        var k = 0
        while k < path.segments.count {
            guard let c = child(at, path.segments[k]) else { return nil }
            guard let f = follow(c) else { return nil }
            at = f
            k += 1
        }
        return at
    }

    /// The absolute path of a node.
    func path(_ id: NodeId) -> AmlPath {
        var segs = UniqueArray<NameSeg>()
        var at: NodeId? = id
        while let n = at {
            guard let i = slotIndex(n) else { break }
            if slots.span[i].node.parent != nil { segs.append(slots.span[i].node.name) }
            at = slots.span[i].node.parent
        }
        // `segs.reverse()`
        var a = 0
        var b = segs.count - 1
        while a < b {
            segs.swapAt(a, b)
            a += 1
            b -= 1
        }
        return AmlPath(segments: segs)
    }

    /// Every live node in depth-first definition order, starting at `from`.
    func walk(_ from: NodeId) -> UniqueArray<NodeId> {
        var out = UniqueArray<NodeId>()
        var stack = UniqueArray<NodeId>()
        stack.append(from)
        while let n = stack.popLast() {
            guard let i = slotIndex(n) else { continue }
            out.append(n)
            var k = slots.span[i].node.children.count - 1
            while k >= 0 {
                stack.append(slots.span[i].node.children[k])
                k -= 1
            }
        }
        return out
    }
}
