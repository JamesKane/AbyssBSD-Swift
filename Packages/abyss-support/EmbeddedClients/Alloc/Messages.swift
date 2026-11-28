// SPDX-License-Identifier: BSD-2-Clause
// New: an Embedded client of Alloc (the driver's client check, docs/design/ALLOC.md §5): the
// shapes lib/aml needs. A recursive ~Copyable enum through TryArray (through UniqueBox it needs
// more than 8 GB to compile), a fallible reserve mapped to an error, and reserve-then-append.
// None of it may reach ARC.
import Alloc

enum Value: ~Copyable {
    case integer(UInt64)
    case package(TryArray<Value>)
    case reference(TryArray<Value>)  // a boxed Value, as Rust's Box

    borrowing func clone() throws(AllocError) -> Value {
        switch self {
        case .integer(let n):
            return .integer(n)
        case .package(let a):
            var out = TryArray<Value>()
            try out.reserve(a.count)
            var i = 0
            while i < a.count {
                let v = try a.withElement(at: i) { (e: borrowing Value) throws(AllocError) -> Value in try e.clone() }
                out.append(v)
                i &+= 1
            }
            return .package(out)
        case .reference(let a):
            var out = TryArray<Value>()
            try out.reserve(1)
            let v = try a.withElement(at: 0) { (e: borrowing Value) throws(AllocError) -> Value in try e.clone() }
            out.append(v)
            return .reference(out)
        }
    }

    borrowing func sum() -> UInt64 {
        switch self {
        case .integer(let n): return n
        case .package(let a): return sumAll(a)
        case .reference(let a): return sumAll(a)
        }
    }
}

func sumAll(_ a: borrowing TryArray<Value>) -> UInt64 {
    var s: UInt64 = 0
    var i = 0
    while i < a.count {
        s &+= a.withElement(at: i) { (e: borrowing Value) -> UInt64 in e.sum() }
        i &+= 1
    }
    return s
}

/// `v.try_reserve(n).map_err(|_| E)?; v.push(x)` and a recursive clone.
@c func allocClient(_ n: UInt32) -> UInt64 {
    var pkg = TryArray<Value>()
    do throws(AllocError) {
        try pkg.reserve(Int(n) + 1)
    } catch {
        return 0
    }
    var i: UInt32 = 0
    while i < n { pkg.append(.integer(UInt64(i))); i &+= 1 }
    var inner = TryArray<Value>()
    do throws(AllocError) { try inner.tryAppend(.integer(100)) } catch { return 0 }
    pkg.append(.reference(inner))
    let v = Value.package(pkg)
    do throws(AllocError) {
        let w = try v.clone()
        return v.sum() &+ w.sum()
    } catch {
        return 0
    }
}

@c func allocClientBytes(_ n: UInt32) -> UInt64 {
    var bytes = TryArray<UInt8>()
    let src: InlineArray<4, UInt8> = [1, 2, 3, 4]
    do throws(AllocError) {
        try bytes.append(copying: src.span)
        try bytes.reserveExact(Int(n))
    } catch { return 0 }
    var s: UInt64 = 0
    var k = 0
    while k < bytes.count { s &+= UInt64(bytes[k]); k &+= 1 }
    return s &+ UInt64(bytes.capacity)
}
