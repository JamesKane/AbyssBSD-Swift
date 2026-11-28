// SPDX-License-Identifier: BSD-2-Clause
// Probe client: the shapes lib/aml needs. This file must hold no u-n-s-a-f-e token.
import Shared

struct NodeId: BitwiseCopyable, Equatable { var index: UInt32; var generation: UInt32 }

struct Method: ~Copyable {
    var data: SharedBytes
    var start: Int
    var end: Int
    borrowing func clone() -> Method { Method(data: data.clone(), start: start, end: end) }
}

struct FieldUnit: ~Copyable {
    var bitOffset: UInt64
    var connection: SharedBytes?
    borrowing func clone() -> FieldUnit {
        FieldUnit(bitOffset: bitOffset, connection: connection.clone())
    }
}

enum Object: ~Copyable {
    case scope
    case method(Method)
    case field(FieldUnit)
}

struct Slot: ~Copyable {
    var generation: UInt32
    var alive: Bool
    var object: Object
}

struct Namespace: ~Copyable {
    var slots = UniqueArray<Slot>()
    var free = UniqueArray<UInt32>()

    mutating func add(_ o: consuming Object) -> NodeId {
        if let i = free.popLast() {
            slots[Int(i)].object = o
            slots[Int(i)].alive = true
            return NodeId(index: i, generation: slots[Int(i)].generation)
        }
        slots.append(Slot(generation: 0, alive: true, object: o))
        return NodeId(index: UInt32(slots.count - 1), generation: 0)
    }

    mutating func remove(_ id: NodeId) {
        let i = Int(id.index)
        if i >= slots.count || !slots[i].alive || slots[i].generation != id.generation { return }
        slots[i].object = .scope            // drops the old object, and its handle
        slots[i].alive = false
        slots[i].generation &+= 1
        free.append(id.index)
    }

    func withObject<R: ~Copyable>(_ id: NodeId, _ body: (borrowing Object) -> R) -> R? {
        let i = Int(id.index)
        if i >= slots.count || !slots[i].alive || slots[i].generation != id.generation { return nil }
        return body(slots[i].object)
    }
}

/// As Rust's Cursor: owns a reference to the bytes.
struct Cursor: ~Copyable {
    let data: SharedBytes
    var pos: Int
    var end: Int
    init(_ data: consuming SharedBytes, _ pos: Int, _ end: Int) {
        self.end = min(end, data.count); self.pos = pos; self.data = data
    }
    borrowing func sub(_ pos: Int, _ end: Int) -> Cursor { Cursor(data.clone(), pos, end) }
    mutating func u8() -> UInt8? {
        if pos >= end { return nil }
        let b = data.span[pos]; pos += 1; return b
    }
}

struct Interp: ~Copyable {
    var ns = Namespace()
    var sum: UInt64 = 0

    mutating func load(_ table: Span<UInt8>) -> NodeId {
        let data = SharedBytes(copying: table)
        var cur = Cursor(data, 0, table.count)
        // A method defined mid-execution takes a reference from the cursor (exec.rs:294).
        let m = Method(data: cur.data.clone(), start: 1, end: table.count)
        _ = cur.u8()
        return ns.add(.method(m))
    }

    /// exec.rs:1140: clone the method out, run its bytes while the namespace changes under them.
    mutating func invoke(_ node: NodeId, depth: Int) -> Int {
        let got: Method?? = ns.withObject(node) { (o: borrowing Object) -> Method? in
            switch o {
            case .method(let m): return m.clone()
            default: return nil
            }
        }
        guard case .some(.some(let m)) = got else { return -1 }
        var cur = Cursor(m.data.clone(), m.start, m.end)
        var temps = UniqueArray<NodeId>()
        var made = 0
        while let b = cur.u8() {
            sum &+= UInt64(b)
            if b == 0x5b {
                // A Connection: one blob, shared by the field units that follow (exec.rs:708-722).
                var conn: SharedBytes? = nil
                var bytes = UniqueArray<UInt8>()
                bytes.append(b); bytes.append(1); bytes.append(2)
                conn = SharedBytes(copying: bytes.span)
                var k = 0
                while k < 3 {
                    temps.append(ns.add(.field(FieldUnit(bitOffset: UInt64(k), connection: conn.clone()))))
                    k += 1; made += 1
                }
            }
            if b == 0x14 && depth < 3 {
                // The method deletes ITSELF, then calls a sub-range: the cursor keeps the bytes alive.
                ns.remove(node)
                var body = cur.sub(cur.pos, cur.end)
                while let x = body.u8() { sum &+= UInt64(x) }
            }
        }
        var i = temps.count
        while i > 0 { i -= 1; ns.remove(temps[i]) }
        return made
    }
}

func equalConnection(_ a: borrowing SharedBytes?, _ b: borrowing SharedBytes?) -> Bool {
    switch a {
    case .none:
        switch b { case .none: return true; case .some: return false }
    case .some(let x):
        switch b { case .none: return false; case .some(let y): return x == y }
    }
}

@_cdecl("client_run")
public func clientRun(_ seed: UInt8) -> Int {
    var bytes = UniqueArray<UInt8>()
    var i: UInt8 = 0
    while i < 64 { bytes.append(i == 10 || i == 30 ? 0x5b : (i == 40 ? 0x14 : seed &+ i)); i += 1 }
    var it = Interp()
    let n = it.load(bytes.span)
    let made = it.invoke(n, depth: 0)
    return made &+ Int(truncatingIfNeeded: it.sum)
}
