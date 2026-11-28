// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/demangle/src/v0.rs (9a63d8e).
//
// The v0 mangling scheme (RFC 2603, "v0 Symbol Format" in the rustc book).
//
// A recursive-descent printer over the symbol bytes. Backrefs re-enter the
// printer at an earlier offset, so every recursive entry counts against a
// depth cap and a total-work cap, and a backref must point strictly before
// itself. Output uses the alternate form: crate disambiguators and the type
// suffixes of constant generic arguments are omitted.
//
// Differences from Rust:
// - Slices of the symbol (`Ident`, the hex digits) are `(lo, hi)` index pairs; the `Parser`
//   and `Printer` hold the symbol as a `Span<UInt8>`, so they are `~Escapable`.
// - The printer is generic over the output and takes it as an `inout` argument of every
//   method (a struct cannot hold an `inout`). Rust's closure helpers (`nested`, `at_backref`,
//   `skipped`, `in_binder_scope`) are `defer` blocks, and `list`'s callback is a `ListKind`.
// - `u128` is never formed. A constant's hex digits are converted to decimal digit by digit
//   (`uint`), and `0x...` is printed exactly when Rust's `hex_value` would overflow: more
//   than 32 significant hex digits. `bool` and `char` constants test the digits directly.
// - `format_args!("{c:?}")` and `c.escape_debug()` are `emitEscaped`, using EscapeTable.swift.
// - `usize` values that Rust holds in 64 bits are `Int`: a decimal length of 2^63 or more
//   is `invalid` here, as it is in Rust (it cannot fit the symbol).

import Fmt

/// Maximum nesting of paths, types and constants (backrefs included).
let maxDepth = 64
/// Maximum number of grammar nodes visited, printed or skipped.
let maxSteps = 1 << 16

/// Demangles `whole`, the part of a v0 symbol after `_R`.
func demangleV0<O: TextOutput & ~Copyable>(_ whole: Span<UInt8>, _ out: inout O) throws(Failure) {
    // An encoding version number would follow `_R` directly; only the
    // implicit version 0 exists.
    if whole.count == 0 || (whole[0] >= 0x30 && whole[0] <= 0x39) { throw .invalid }
    // Vendor-specific suffixes (`.llvm.1234`, `.0`, `$...`) are dropped; the
    // grammar itself never uses either character.
    var end = 0
    while end < whole.count && whole[end] != 0x2E && whole[end] != 0x24 { end += 1 }
    let sym = whole.extracting(0..<end)
    try dryRunThenPrint(&out) { (live, out) throws(Failure) in
        var printer = Printer<O>(sym: sym, live: live)
        try printer.symbol(&out)
    }
}

/// A decoded identifier: plain ASCII, or the two halves of a punycode one, as index ranges.
struct Ident {
    var asciiLo: Int
    var asciiHi: Int
    var punyLo: Int
    var punyHi: Int

    var isEmpty: Bool { asciiLo == asciiHi && punyLo == punyHi }
}

/// A cursor over the symbol bytes.
struct Parser: ~Escapable {
    let sym: Span<UInt8>
    var pos: Int

    @_lifetime(copy sym)
    init(sym: Span<UInt8>, pos: Int) {
        self.sym = sym
        self.pos = pos
    }

    func peek() -> UInt8? {
        pos < sym.count ? sym[pos] : nil
    }

    mutating func eat(_ b: UInt8) -> Bool {
        if peek() == b {
            pos += 1
            return true
        }
        return false
    }

    mutating func next() throws(Failure) -> UInt8 {
        guard let b = peek() else { throw .invalid }
        pos += 1
        return b
    }

    mutating func back() {
        if pos > 0 { pos -= 1 }
    }

    /// `base-62-number = {digit | lower | upper} "_"`, where `_` alone is 0
    /// and digits `n_` encode `n + 1`.
    mutating func integer62() throws(Failure) -> UInt64 {
        if eat(UInt8(ascii: "_")) { return 0 }
        var x: UInt64 = 0
        while true {
            let b = try next()
            let d: UInt8
            if b == UInt8(ascii: "_") {
                break
            } else if b >= 0x30 && b <= 0x39 {
                d = b - 0x30
            } else if b >= 0x61 && b <= 0x7A {
                d = b - 0x61 + 10
            } else if b >= 0x41 && b <= 0x5A {
                d = b - 0x41 + 36
            } else {
                throw .invalid
            }
            let (scaled, o1) = x.multipliedReportingOverflow(by: 62)
            let (sum, o2) = scaled.addingReportingOverflow(UInt64(d))
            if o1 || o2 { throw .invalid }
            x = sum
        }
        let (r, o) = x.addingReportingOverflow(1)
        if o { throw .invalid }
        return r
    }

    /// `[tag base-62-number]`: 0 when absent, the number plus one otherwise.
    mutating func optInteger62(_ tag: UInt8) throws(Failure) -> UInt64 {
        if !eat(tag) { return 0 }
        let (r, o) = try integer62().addingReportingOverflow(1)
        if o { throw .invalid }
        return r
    }

    /// `disambiguator = "s" base-62-number`.
    mutating func disambiguator() throws(Failure) -> UInt64 {
        try optInteger62(UInt8(ascii: "s"))
    }

    /// `decimal-number = "0" | non-zero-digit {digit}`.
    mutating func decimal() throws(Failure) -> Int {
        let first = try next()
        if !(first >= 0x30 && first <= 0x39) { throw .invalid }
        var x = Int(first - 0x30)
        if x == 0 { return 0 }
        while let b = peek(), b >= 0x30 && b <= 0x39 {
            pos += 1
            let (scaled, o1) = x.multipliedReportingOverflow(by: 10)
            let (sum, o2) = scaled.addingReportingOverflow(Int(b - 0x30))
            if o1 || o2 { throw .invalid }
            x = sum
        }
        return x
    }

    /// `["u"] decimal-number ["_"] bytes`.
    mutating func undisambiguatedIdent() throws(Failure) -> Ident {
        let isPunycode = eat(UInt8(ascii: "u"))
        let len = try decimal()
        _ = eat(UInt8(ascii: "_"))
        let (end, o) = pos.addingReportingOverflow(len)
        if o || end > sym.count { throw .invalid }
        let lo = pos
        pos = end
        if !isPunycode {
            return Ident(asciiLo: lo, asciiHi: end, punyLo: 0, punyHi: 0)
        }
        // The last `_` (Rust's stand-in for `-`) separates the literal
        // characters from the encoded insertions.
        var i = end
        while i > lo {
            i -= 1
            if sym[i] == UInt8(ascii: "_") {
                return Ident(asciiLo: lo, asciiHi: i, punyLo: i + 1, punyHi: end)
            }
        }
        return Ident(asciiLo: lo, asciiHi: lo, punyLo: lo, punyHi: end)
    }

    /// `identifier = [disambiguator] undisambiguated-identifier`.
    mutating func ident() throws(Failure) -> (UInt64, Ident) {
        let dis = try disambiguator()
        return (dis, try undisambiguatedIdent())
    }

    /// Lowercase hex digits up to and including the terminating `_`: the bounds of the digits.
    mutating func hexDigits() throws(Failure) -> (lo: Int, hi: Int) {
        let start = pos
        while true {
            let b = try next()
            if (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) { continue }
            if b == UInt8(ascii: "_") { break }
            throw .invalid
        }
        return (start, pos - 1)
    }

    /// `backref = "B" base-62-number` (the `B` already consumed): the offset of the target,
    /// which must precede the backref itself.
    mutating func backrefTarget() throws(Failure) -> Int {
        let at = pos > 0 ? pos - 1 : 0
        guard let target = Int(exactly: try integer62()) else { throw .invalid }
        if target >= at { throw .invalid }
        return target
    }
}

/// Basic type codes.
private func basicType(_ b: UInt8) -> StaticString? {
    switch b {
    case UInt8(ascii: "a"): return "i8"
    case UInt8(ascii: "b"): return "bool"
    case UInt8(ascii: "c"): return "char"
    case UInt8(ascii: "d"): return "f64"
    case UInt8(ascii: "e"): return "str"
    case UInt8(ascii: "f"): return "f32"
    case UInt8(ascii: "h"): return "u8"
    case UInt8(ascii: "i"): return "isize"
    case UInt8(ascii: "j"): return "usize"
    case UInt8(ascii: "l"): return "i32"
    case UInt8(ascii: "m"): return "u32"
    case UInt8(ascii: "n"): return "i128"
    case UInt8(ascii: "o"): return "u128"
    case UInt8(ascii: "s"): return "i16"
    case UInt8(ascii: "t"): return "u16"
    case UInt8(ascii: "u"): return "()"
    case UInt8(ascii: "v"): return "..."
    case UInt8(ascii: "x"): return "i64"
    case UInt8(ascii: "y"): return "u64"
    case UInt8(ascii: "z"): return "!"
    case UInt8(ascii: "p"): return "_"
    default: return nil
    }
}

/// What `Printer.list` runs for each element.
private enum ListKind {
    case genericArg
    case ty
    /// A constant in value position.
    case konst
    case dynTrait
    /// `identifier const`, a struct constant's field.
    case field
}

private func hexDigit(_ d: UInt8) -> UInt8? {
    if d >= 0x30 && d <= 0x39 { return d - 0x30 }
    if d >= 0x61 && d <= 0x66 { return d - 0x61 + 10 }
    return nil
}

/// Whether `escape_debug` writes the character `c` (U+0080 or above) as `\u{...}`.
private func isEscapedAbove(_ c: UInt32) -> Bool {
    var lo = 0
    var hi = escapedRangeCount
    while lo < hi {
        let mid = lo + (hi - lo) / 2
        if escapedRanges[2 * mid + 1] < c {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return lo < escapedRangeCount && escapedRanges[2 * lo] <= c
}

struct Printer<O: TextOutput & ~Copyable>: ~Copyable, ~Escapable {
    var p: Parser
    var sink: Sink
    /// Nonzero while parsing something that is not printed (impl paths,
    /// the instantiating crate).
    var skip = 0
    var depth = 0
    var steps = 0
    /// Lifetimes bound by enclosing `for<...>` binders.
    var boundLifetimes: UInt64 = 0

    @_lifetime(copy sym)
    init(sym: Span<UInt8>, live: Bool) {
        p = Parser(sym: sym, pos: 0)
        sink = Sink(live: live)
    }

    // MARK: Output

    mutating func emit(_ s: StaticString, _ out: inout O) throws(Failure) {
        if skip > 0 { return }
        try sink.literal(s, &out)
    }

    mutating func emitScalar(_ c: UInt32, _ out: inout O) throws(Failure) {
        if skip > 0 { return }
        try sink.scalar(c, &out)
    }

    mutating func emitNumber(_ v: UInt64, hex: Bool = false, _ out: inout O) throws(Failure) {
        if skip > 0 { return }
        try sink.number(v, hex: hex, &out)
    }

    mutating func emitText(_ s: Span<UInt8>, _ out: inout O) throws(Failure) {
        if skip > 0 { return }
        try sink.text(s, &out)
    }

    /// Writes `sym[lo..<hi]`, which must be valid UTF-8.
    mutating func emitSym(_ lo: Int, _ hi: Int, _ out: inout O) throws(Failure) {
        let s = p.sym.extracting(lo..<hi)
        try emitText(s, &out)
    }

    /// `core::str::from_utf8(sym[lo..<hi])?`, then `emit`.
    mutating func emitCheckedSym(_ lo: Int, _ hi: Int, _ out: inout O) throws(Failure) {
        let s = p.sym.extracting(lo..<hi)
        if !isValidUtf8(s) { throw .invalid }
        try emitText(s, &out)
    }

    // MARK: Limits

    /// Counts one unit of work.
    mutating func step() throws(Failure) {
        steps += 1
        if steps > maxSteps { throw .tooComplex }
    }

    /// Counts a level of nesting, enforcing the depth and work caps. The caller decrements
    /// `depth` (in a `defer`) once this has returned.
    mutating func enter() throws(Failure) {
        try step()
        if depth >= maxDepth { throw .tooComplex }
        depth += 1
    }

    /// Runs `element` for each element up to the closing `E`, printing `sep`
    /// between them; returns the element count.
    private mutating func list(_ sep: StaticString, _ kind: ListKind, _ out: inout O) throws(Failure) -> Int {
        var n = 0
        while !p.eat(UInt8(ascii: "E")) {
            try step()
            if n > 0 { try emit(sep, &out) }
            switch kind {
            case .genericArg: try genericArg(&out)
            case .ty: try ty(&out)
            case .konst: try konst(true, &out)
            case .dynTrait: try dynTrait(&out)
            case .field:
                let (_, name) = try p.ident()
                try ident(name, &out)
                try emit(": ", &out)
                try konst(true, &out)
            }
            n += 1
        }
        return n
    }

    /// `symbol-name = "_R" path [instantiating-crate]` (vendor suffix already
    /// stripped).
    mutating func symbol(_ out: inout O) throws(Failure) {
        try path(true, &out)
        if p.peek() != nil {
            skip += 1
            defer { skip -= 1 }
            try path(false, &out)
        }
        if p.peek() != nil { throw .invalid }
    }

    mutating func ident(_ id: Ident, _ out: inout O) throws(Failure) {
        if id.punyLo == id.punyHi {
            return try emitCheckedSym(id.asciiLo, id.asciiHi, &out)
        }
        var buf = InlineArray<128, UInt32>(repeating: 0)
        let ascii = p.sym.extracting(id.asciiLo..<id.asciiHi)
        let puny = p.sym.extracting(id.punyLo..<id.punyHi)
        if let n = punycodeDecode(ascii, puny, &buf) {
            var i = 0
            while i < n {
                try emitScalar(buf[i], &out)
                i += 1
            }
        } else {
            // Undecodable: show the encoded form.
            if !isValidUtf8(ascii) || !isValidUtf8(puny) { throw .invalid }
            try emit("punycode{", &out)
            if id.asciiLo != id.asciiHi {
                try emitSym(id.asciiLo, id.asciiHi, &out)
                try emit("-", &out)
            }
            try emitSym(id.punyLo, id.punyHi, &out)
            try emit("}", &out)
        }
    }

    /// Prints a lifetime given its de Bruijn index (0 is the erased `'_`).
    mutating func lifetime(_ index: UInt64, _ out: inout O) throws(Failure) {
        if index == 0 { return try emit("'_", &out) }
        let (depth, o) = boundLifetimes.subtractingReportingOverflow(index)
        if o { throw .invalid }
        if depth < 26 {
            try emit("'", &out)
            try emitScalar(0x61 + UInt32(depth), &out)
        } else {
            try emit("'_", &out)
            try emitNumber(depth, &out)
        }
    }

    /// `binder = "G" base-62-number`: prints `for<'a, ...> ` and binds the
    /// lifetimes. The caller restores `boundLifetimes` afterwards.
    mutating func binder(_ out: inout O) throws(Failure) {
        let count = try p.optInteger62(UInt8(ascii: "G"))
        if count == 0 { return }
        try emit("for<", &out)
        var i: UInt64 = 0
        while i < count {
            try step()
            if i > 0 { try emit(", ", &out) }
            let (next, o) = boundLifetimes.addingReportingOverflow(1)
            if o { throw .tooComplex }
            boundLifetimes = next
            try lifetime(1, &out)
            // `step` fails long before `i` reaches `count`'s 64-bit limit.
            i += 1
        }
        try emit("> ", &out)
    }

    // MARK: Paths

    mutating func path(_ inValue: Bool, _ out: inout O) throws(Failure) {
        try enter()
        defer { depth -= 1 }
        try pathInner(inValue, &out)
    }

    private mutating func pathInner(_ inValue: Bool, _ out: inout O) throws(Failure) {
        switch try p.next() {
        // Crate root; the disambiguator hash is not printed.
        case UInt8(ascii: "C"):
            let (_, id) = try p.ident()
            try ident(id, &out)
        case UInt8(ascii: "N"):
            let ns = try p.next()
            let isLower = ns >= 0x61 && ns <= 0x7A
            let isUpper = ns >= 0x41 && ns <= 0x5A
            if !(isLower || isUpper) { throw .invalid }
            try path(inValue, &out)
            let (dis, id) = try p.ident()
            if isLower {
                // Implementation-internal namespaces may be unnamed
                // (constructors, lint statics); nothing to print then.
                if id.isEmpty { return }
                try emit("::", &out)
                return try ident(id, &out)
            }
            try emit("::{", &out)
            switch ns {
            case UInt8(ascii: "C"): try emit("closure", &out)
            case UInt8(ascii: "S"): try emit("shim", &out)
            default: try emitScalar(UInt32(ns), &out)
            }
            if !id.isEmpty {
                try emit(":", &out)
                try ident(id, &out)
            }
            try emit("#", &out)
            try emitNumber(dis, &out)
            try emit("}", &out)
        case UInt8(ascii: "M"):
            try implPath(&out)
            try emit("<", &out)
            try ty(&out)
            try emit(">", &out)
        case UInt8(ascii: "X"):
            try implPath(&out)
            try emit("<", &out)
            try ty(&out)
            try emit(" as ", &out)
            try path(false, &out)
            try emit(">", &out)
        case UInt8(ascii: "Y"):
            try emit("<", &out)
            try ty(&out)
            try emit(" as ", &out)
            try path(false, &out)
            try emit(">", &out)
        case UInt8(ascii: "I"):
            try path(inValue, &out)
            if inValue { try emit("::", &out) }
            try emit("<", &out)
            _ = try list(", ", .genericArg, &out)
            try emit(">", &out)
        case UInt8(ascii: "B"):
            let target = try p.backrefTarget()
            let resume = p.pos
            p.pos = target
            defer { p.pos = resume }
            try path(inValue, &out)
        default:
            throw .invalid
        }
    }

    /// `impl-path = [disambiguator] path`, which is never printed.
    private mutating func implPath(_ out: inout O) throws(Failure) {
        _ = try p.disambiguator()
        skip += 1
        defer { skip -= 1 }
        try path(false, &out)
    }

    /// Prints a path that may end in generic arguments, leaving their `<`
    /// open so a `dyn` trait's associated-type bindings can join the list.
    /// Returns whether a `<` was left open.
    private mutating func pathMaybeOpen(_ out: inout O) throws(Failure) -> Bool {
        try enter()
        defer { depth -= 1 }
        if p.eat(UInt8(ascii: "B")) {
            let target = try p.backrefTarget()
            let resume = p.pos
            p.pos = target
            defer { p.pos = resume }
            return try pathMaybeOpen(&out)
        } else if p.eat(UInt8(ascii: "I")) {
            try path(false, &out)
            try emit("<", &out)
            _ = try list(", ", .genericArg, &out)
            return true
        } else {
            try path(false, &out)
            return false
        }
    }

    /// `generic-arg = lifetime | type | "K" const`.
    private mutating func genericArg(_ out: inout O) throws(Failure) {
        if p.eat(UInt8(ascii: "L")) {
            let lt = try p.integer62()
            try lifetime(lt, &out)
        } else if p.eat(UInt8(ascii: "K")) {
            try konst(false, &out)
        } else {
            try ty(&out)
        }
    }

    // MARK: Types

    mutating func ty(_ out: inout O) throws(Failure) {
        try enter()
        defer { depth -= 1 }
        try tyInner(&out)
    }

    private mutating func tyInner(_ out: inout O) throws(Failure) {
        let tag = try p.next()
        if let name = basicType(tag) {
            return try emit(name, &out)
        }
        switch tag {
        case UInt8(ascii: "R"), UInt8(ascii: "Q"):
            try emit("&", &out)
            if p.eat(UInt8(ascii: "L")) {
                let lt = try p.integer62()
                if lt != 0 {
                    try lifetime(lt, &out)
                    try emit(" ", &out)
                }
            }
            if tag == UInt8(ascii: "Q") { try emit("mut ", &out) }
            try ty(&out)
        case UInt8(ascii: "P"):
            try emit("*const ", &out)
            try ty(&out)
        case UInt8(ascii: "O"):
            try emit("*mut ", &out)
            try ty(&out)
        case UInt8(ascii: "A"):
            try emit("[", &out)
            try ty(&out)
            try emit("; ", &out)
            try konst(true, &out)
            try emit("]", &out)
        case UInt8(ascii: "S"):
            try emit("[", &out)
            try ty(&out)
            try emit("]", &out)
        case UInt8(ascii: "T"):
            try emit("(", &out)
            let n = try list(", ", .ty, &out)
            if n == 1 { try emit(",", &out) }
            try emit(")", &out)
        case UInt8(ascii: "F"):
            let saved = boundLifetimes
            defer { boundLifetimes = saved }
            try fnSig(&out)
        case UInt8(ascii: "D"):
            try dynBounds(&out)
        case UInt8(ascii: "B"):
            let target = try p.backrefTarget()
            let resume = p.pos
            p.pos = target
            defer { p.pos = resume }
            try ty(&out)
        default:
            p.back()
            try path(false, &out)
        }
    }

    /// `fn-sig = [binder] ["U"] ["K" abi] {type} "E" type`.
    private mutating func fnSig(_ out: inout O) throws(Failure) {
        try binder(&out)
        if p.eat(UInt8(ascii: "U")) { try emit("unsafe ", &out) }
        if p.eat(UInt8(ascii: "K")) {
            try emit("extern \"", &out)
            if p.eat(UInt8(ascii: "C")) {
                try emit("C", &out)
            } else {
                let abi = try p.undisambiguatedIdent()
                if abi.punyLo != abi.punyHi { throw .invalid }
                // `_` stands for `-` (`system_unwind` is "system-unwind").
                var part = 0
                var start = abi.asciiLo
                var j = abi.asciiLo
                while true {
                    if j == abi.asciiHi || p.sym[j] == UInt8(ascii: "_") {
                        if part > 0 { try emit("-", &out) }
                        try emitCheckedSym(start, j, &out)
                        part += 1
                        start = j + 1
                        if j == abi.asciiHi { break }
                    }
                    j += 1
                }
            }
            try emit("\" ", &out)
        }
        try emit("fn(", &out)
        _ = try list(", ", .ty, &out)
        try emit(")", &out)
        if !p.eat(UInt8(ascii: "u")) {
            try emit(" -> ", &out)
            try ty(&out)
        }
    }

    /// `"D" dyn-bounds lifetime`, with `dyn-bounds = [binder] {dyn-trait} "E"`.
    private mutating func dynBounds(_ out: inout O) throws(Failure) {
        try emit("dyn ", &out)
        do {
            let saved = boundLifetimes
            defer { boundLifetimes = saved }
            try binder(&out)
            _ = try list(" + ", .dynTrait, &out)
        }
        if !p.eat(UInt8(ascii: "L")) { throw .invalid }
        let lt = try p.integer62()
        if lt != 0 {
            try emit(" + ", &out)
            try lifetime(lt, &out)
        }
    }

    /// `dyn-trait = path {"p" undisambiguated-identifier type}`.
    private mutating func dynTrait(_ out: inout O) throws(Failure) {
        var open = try pathMaybeOpen(&out)
        while p.eat(UInt8(ascii: "p")) {
            try step()
            try emit(open ? ", " : "<", &out)
            open = true
            let name = try p.undisambiguatedIdent()
            try ident(name, &out)
            try emit(" = ", &out)
            try ty(&out)
        }
        if open { try emit(">", &out) }
    }

    // MARK: Constants

    private mutating func konst(_ inValue: Bool, _ out: inout O) throws(Failure) {
        try enter()
        defer { depth -= 1 }
        try konstInner(inValue, &out)
    }

    /// `const = type const-data | "p" | backref`, plus the structural
    /// constants (`R`, `Q`, `A`, `T`, `V`) of the extended grammar.
    private mutating func konstInner(_ inValue: Bool, _ out: inout O) throws(Failure) {
        let tag = try p.next()
        switch tag {
        case UInt8(ascii: "p"):
            try emit("_", &out)
        case UInt8(ascii: "B"):
            let target = try p.backrefTarget()
            let resume = p.pos
            p.pos = target
            defer { p.pos = resume }
            try konst(inValue, &out)
        case UInt8(ascii: "h"), UInt8(ascii: "t"), UInt8(ascii: "m"),
            UInt8(ascii: "y"), UInt8(ascii: "o"), UInt8(ascii: "j"):
            let hex = try p.hexDigits()
            try uint(hex.lo, hex.hi, &out)
        case UInt8(ascii: "a"), UInt8(ascii: "s"), UInt8(ascii: "l"),
            UInt8(ascii: "x"), UInt8(ascii: "n"), UInt8(ascii: "i"):
            if p.eat(UInt8(ascii: "n")) { try emit("-", &out) }
            let hex = try p.hexDigits()
            try uint(hex.lo, hex.hi, &out)
        case UInt8(ascii: "b"):
            let hex = try p.hexDigits()
            let s = significant(hex.lo, hex.hi)
            if s == hex.hi {
                try emit("false", &out)
            } else if hex.hi - s == 1 && p.sym[s] == UInt8(ascii: "1") {
                try emit("true", &out)
            } else {
                throw .invalid
            }
        case UInt8(ascii: "c"):
            let hex = try p.hexDigits()
            let s = significant(hex.lo, hex.hi)
            // A value past `u32::MAX` is not a character.
            if hex.hi - s > 8 { throw .invalid }
            var v: UInt32 = 0
            var i = s
            while i < hex.hi {
                guard let d = hexDigit(p.sym[i]) else { throw .invalid }
                v = v << 4 | UInt32(d)
                i += 1
            }
            if Unicode.Scalar(v) == nil { throw .invalid }
            try emit("'", &out)
            try emitEscaped(v, doubleQuote: false, singleQuote: true, &out)
            try emit("'", &out)
        case UInt8(ascii: "e"):
            try strLiteral(&out)
        case UInt8(ascii: "R"), UInt8(ascii: "Q"), UInt8(ascii: "A"), UInt8(ascii: "T"), UInt8(ascii: "V"):
            // Structural constants read as expressions; in type position
            // they are wrapped in a block.
            if !inValue { try emit("{", &out) }
            try structuralConst(tag, &out)
            if !inValue { try emit("}", &out) }
        default:
            throw .invalid
        }
    }

    private mutating func structuralConst(_ tag: UInt8, _ out: inout O) throws(Failure) {
        switch tag {
        case UInt8(ascii: "R"), UInt8(ascii: "Q"):
            // `&"str"` is printed as just the literal.
            if tag == UInt8(ascii: "R") && p.eat(UInt8(ascii: "e")) {
                return try strLiteral(&out)
            }
            try emit(tag == UInt8(ascii: "Q") ? "&mut " : "&", &out)
            try konst(true, &out)
        case UInt8(ascii: "A"):
            try emit("[", &out)
            _ = try list(", ", .konst, &out)
            try emit("]", &out)
        case UInt8(ascii: "T"):
            try emit("(", &out)
            let n = try list(", ", .konst, &out)
            if n == 1 { try emit(",", &out) }
            try emit(")", &out)
        case UInt8(ascii: "V"):
            try path(true, &out)
            switch try p.next() {
            case UInt8(ascii: "U"):
                break
            case UInt8(ascii: "T"):
                try emit("(", &out)
                _ = try list(", ", .konst, &out)
                try emit(")", &out)
            case UInt8(ascii: "S"):
                try emit(" { ", &out)
                _ = try list(", ", .field, &out)
                try emit(" }", &out)
            default:
                throw .invalid
            }
        default:
            throw .invalid
        }
    }

    /// `e` constant data: the UTF-8 bytes as hex pairs, ending in `_`.
    private mutating func strLiteral(_ out: inout O) throws(Failure) {
        let hex = try p.hexDigits()
        if (hex.hi - hex.lo) % 2 != 0 { throw .invalid }
        try emit("\"", &out)
        var buf = InlineArray<4, UInt8>(repeating: 0)
        var have = 0
        var i = hex.lo
        while i < hex.hi {
            try step()
            guard let hi = hexDigit(p.sym[i]), let lo = hexDigit(p.sym[i + 1]) else { throw .invalid }
            // `buf` holds at most one incomplete sequence, so `have` is below 4 here.
            if have >= 4 { throw .invalid }
            buf[have] = hi << 4 | lo
            have += 1
            let pending = buf.span.extracting(0..<have)
            let dec = decodeUtf8(pending, at: 0)
            switch dec.kind {
            case .valid:
                if dec.scalar == 0x27 {
                    try emitScalar(dec.scalar, &out)
                } else {
                    try emitEscaped(dec.scalar, doubleQuote: true, singleQuote: true, &out)
                }
                have = 0
            // Incomplete sequence: wait for more bytes.
            case .incomplete: break
            case .invalid: throw .invalid
            }
            i += 2
        }
        if have != 0 { throw .invalid }
        try emit("\"", &out)
    }

    /// `char::escape_debug`, as `Debug` for `char` and `str` use it. A `'` is escaped only
    /// when `singleQuote`, a `"` only when `doubleQuote`.
    private mutating func emitEscaped(
        _ c: UInt32, doubleQuote: Bool, singleQuote: Bool, _ out: inout O
    ) throws(Failure) {
        switch c {
        case 0x00: try emit("\\0", &out)
        case 0x09: try emit("\\t", &out)
        case 0x0D: try emit("\\r", &out)
        case 0x0A: try emit("\\n", &out)
        case 0x5C: try emit("\\\\", &out)
        case 0x22 where doubleQuote: try emit("\\\"", &out)
        case 0x27 where singleQuote: try emit("\\'", &out)
        default:
            let escaped = c < 0x20 || c == 0x7F || (c >= 0x80 && isEscapedAbove(c))
            if escaped {
                try emit("\\u{", &out)
                try emitNumber(UInt64(c), hex: true, &out)
                try emit("}", &out)
            } else {
                try emitScalar(c, &out)
            }
        }
    }

    /// The index of the first digit of `sym[lo..<hi]` that is not a leading zero.
    private func significant(_ lo: Int, _ hi: Int) -> Int {
        var s = lo
        while s < hi && p.sym[s] == UInt8(ascii: "0") { s += 1 }
        return s
    }

    /// Prints hex digits as a decimal integer, or as `0x...` beyond 128 bits.
    private mutating func uint(_ lo: Int, _ hi: Int, _ out: inout O) throws(Failure) {
        let s = significant(lo, hi)
        if hi - s > 32 {
            try emit("0x", &out)
            return try emitSym(lo, hi, &out)
        }
        if skip > 0 { return }
        // Decimal digits, least significant first: at most 39 for 128 bits.
        var digits = InlineArray<40, UInt8>(repeating: 0)
        var used = 0
        var i = s
        while i < hi {
            guard let nibble = hexDigit(p.sym[i]) else { throw .invalid }
            var carry = UInt32(nibble)
            var j = 0
            while j < used {
                let v = UInt32(digits[j]) * 16 + carry
                digits[j] = UInt8(truncatingIfNeeded: v % 10)
                carry = v / 10
                j += 1
            }
            while carry > 0 {
                digits[used] = UInt8(truncatingIfNeeded: carry % 10)
                carry /= 10
                used += 1
            }
            i += 1
        }
        var text = InlineArray<40, UInt8>(repeating: 0x30)
        var n = 0
        while n < used {
            text[n] = 0x30 + digits[used - 1 - n]
            n += 1
        }
        try emitText(text.span.extracting(0..<(used == 0 ? 1 : used)), &out)
    }
}
