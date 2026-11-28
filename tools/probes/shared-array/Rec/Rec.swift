// SPDX-License-Identifier: BSD-2-Clause
// Probe client: aml-shaped recursive ~Copyable graph through TryArray and SharedBytes.
import Shared

public struct Method: ~Copyable {
    public var data: SharedBytes
    public var args: UInt8
    public borrowing func clone() -> Method { Method(data: data.clone(), args: args) }
}

public enum Value: ~Copyable {
    case integer(UInt64)
    case buffer(SharedBytes)
    case package(TryArray<Value>)
    case reference(TryArray<Value>)   // a boxed Location/Value, as Rust's Box
    case method(Method)

    public borrowing func clone() throws(AllocError) -> Value {
        switch self {
        case .integer(let n): return .integer(n)
        case .buffer(let b): return .buffer(b.clone())
        case .method(let m): return .method(m.clone())
        case .package(let a):
            var out = TryArray<Value>()
            try out.reserve(a.count)
            var i = 0
            while i < a.count {
                let v = try a.withElement(at: i) { (e: borrowing Value) throws(AllocError) -> Value in try e.clone() }
                try out.append(v)
                i &+= 1
            }
            return .package(out)
        case .reference(let a):
            var out = TryArray<Value>()
            let v = try a.withElement(at: 0) { (e: borrowing Value) throws(AllocError) -> Value in try e.clone() }
            try out.append(v)
            return .reference(out)
        }
    }
}

public enum Object: ~Copyable {
    case value(Value)
    case method(Method)
    case field(connection: SharedBytes?)
}

@_cdecl("client_run")
public func clientRun() -> Int {
    let bytes: InlineArray<4, UInt8> = [1, 2, 3, 4]
    let b = SharedBytes(copying: bytes.span)
    var pkg = TryArray<Value>()
    do throws(AllocError) {
        try pkg.append(.integer(7))
        try pkg.append(.buffer(b.clone()))
        var inner = TryArray<Value>()
        try inner.append(.method(Method(data: b.clone(), args: 1)))
        try pkg.append(.reference(inner))
        let v = Value.package(pkg)
        let w = try v.clone()
        let o = Object.value(w)
        _ = consume o
        return 0
    } catch {
        return 1
    }
}
