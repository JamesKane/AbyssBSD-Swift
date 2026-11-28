// SPDX-License-Identifier: BSD-2-Clause
// New: an Embedded client of Shared (docs/design/SHARED.md §5): the shapes lib/aml needs. A method
// whose node is deleted while its cursor still reads, three field units sharing one connection
// freed with the method's temporaries, and a recursive ~Copyable value over Alloc.TryArray. The
// client holds no `unsafe`, and none of it may reach ARC or an atomic libcall.
import Alloc
import Shared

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
    case buffer(SharedBytes)
    case package(TryArray<Object>)

    borrowing func clone() throws(AllocError) -> Object {
        switch self {
        case .scope: return .scope
        case .method(let m): return .method(m.clone())
        case .field(let f): return .field(f.clone())
        case .buffer(let b): return .buffer(b.clone())
        case .package(let a):
            var out = TryArray<Object>()
            try out.reserve(a.count)
            var i = 0
            while i < a.count {
                let v = try a.withElement(at: i) { (e: borrowing Object) throws(AllocError) -> Object in try e.clone() }
                out.append(v)
                i &+= 1
            }
            return .package(out)
        }
    }

    borrowing func total() -> UInt64 {
        switch self {
        case .scope: return 0
        case .method(let m): return UInt64(m.data.count)
        case .field(let f):
            switch f.connection {
            case .none: return f.bitOffset
            case .some(let c): return f.bitOffset &+ UInt64(c.count)
            }
        case .buffer(let b): return UInt64(b.count)
        case .package(let a):
            var s: UInt64 = 0
            var i = 0
            while i < a.count {
                s &+= a.withElement(at: i) { (e: borrowing Object) -> UInt64 in e.total() }
                i &+= 1
            }
            return s
        }
    }
}

/// As Rust's Cursor: owns a reference to the bytes.
struct Cursor: ~Copyable {
    let data: SharedBytes
    var pos: Int
    var end: Int
    init(_ data: consuming SharedBytes, _ pos: Int, _ end: Int) {
        self.end = min(end, data.count)
        self.pos = pos
        self.data = data
    }
    borrowing func sub(_ pos: Int, _ end: Int) -> Cursor { Cursor(data.clone(), pos, end) }
    mutating func u8() -> UInt8? {
        if pos >= end { return nil }
        let b = data.span[pos]
        pos &+= 1
        return b
    }
}

struct Namespace: ~Copyable {
    var slots = TryArray<Object>()

    mutating func add(_ o: consuming Object) throws(AllocError) -> Int {
        try slots.tryAppend(o)
        return slots.count - 1
    }

    /// The node's object is dropped, and its handle with it.
    mutating func remove(_ i: Int) {
        slots.updateElement(at: i) { (o: inout Object) in o = .scope }
    }

    func cloneMethod(_ i: Int) -> Method? {
        slots.withElement(at: i) { (o: borrowing Object) -> Method? in
            switch o {
            case .method(let m): return m.clone()
            default: return nil
            }
        }
    }
}

func run(_ table: Span<UInt8>, _ sum: inout UInt64) throws(AllocError) -> Int {
    var ns = Namespace()
    let data = try SharedBytes(tryCopying: table)
    let m = Method(data: data.clone(), start: 1, end: table.count)
    let node = try ns.add(.method(m))
    guard let mm = ns.cloneMethod(node) else { return -1 }
    var cur = Cursor(mm.data.clone(), mm.start, mm.end)
    var temps = TryArray<Int>()
    var made = 0
    while let b = cur.u8() {
        sum &+= UInt64(b)
        if b == 0x5b {
            // A Connection: one blob, shared by the field units that follow.
            let bytes: InlineArray<3, UInt8> = [b, 1, 2]
            let conn: SharedBytes? = try SharedBytes(tryCopying: bytes.span)
            var k = 0
            while k < 3 {
                let id = try ns.add(.field(FieldUnit(bitOffset: UInt64(k), connection: conn.clone())))
                try temps.tryAppend(id)
                k &+= 1
                made &+= 1
            }
        }
        if b == 0x14 {
            // The method deletes ITSELF, then reads a sub-range: the cursor keeps the bytes alive.
            ns.remove(node)
            var body = cur.sub(cur.pos, cur.end)
            while let x = body.u8() { sum &+= UInt64(x) }
        }
    }
    var i = temps.count
    while i > 0 {
        i &-= 1
        ns.remove(temps[i])
    }
    // A recursive value holding shared buffers, cloned through the fallible path.
    var pkg = TryArray<Object>()
    try pkg.tryAppend(.buffer(data.clone()))
    try pkg.tryAppend(.buffer(SharedBytes(tryCopying: table)))
    let v = Object.package(pkg)
    let w = try v.clone()
    return made &+ Int(truncatingIfNeeded: v.total() &+ w.total())
}

@c func sharedClient(_ seed: UInt8) -> UInt64 {
    var bytes = TryArray<UInt8>()
    var i: UInt8 = 0
    do throws(AllocError) {
        try bytes.reserve(64)
    } catch { return 0 }
    while i < 64 {
        bytes.append(i == 10 || i == 30 ? 0x5b : (i == 40 ? 0x14 : seed &+ i))
        i &+= 1
    }
    var sum: UInt64 = 0
    do throws(AllocError) {
        let n = try run(bytes.span, &sum)
        return sum &+ UInt64(truncatingIfNeeded: n)
    } catch { return 0 }
}
