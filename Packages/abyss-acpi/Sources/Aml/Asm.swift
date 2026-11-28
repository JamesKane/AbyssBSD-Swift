// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/aml/src/asm.rs (9a63d8e).
//
// A minimal AML assembler, for tests that need definition blocks no
// firmware in the corpus has (enabled for other crates by the `asm`
// feature). Each function encodes one ASL construct; they trap on input
// AML cannot express (an oversized package), which suits test code.
//
// Differences from Rust:
// - Host only (`#if !hasFeature(Embedded)`): Rust compiled it under `cfg(test)` or the `asm`
//   feature. The functions are static members of `Asm`, they take and return `[UInt8]` (and
//   `String` for ASL text), and a Rust `panic!`/`unwrap` is a trap (`preconditionFailure`,
//   `UInt8(exactly:)!`).
// - Rust names that are Swift keywords or clash: `if_` is `ifTerm`, `else_` is `elseTerm`,
//   `while_` is `whileTerm`, `LOCAL0`/`ARG0` are `local0`/`arg0`, `fix_checksum` is
//   `fixChecksum`, `name_op` is `nameOp`, `power_resource` is `powerResource`.
// - `name("...")` copies the bytes of each segment into a `_`-padded four-byte segment and
//   traps (index out of range) for a segment longer than four, as Rust's `copy_from_slice`
//   panicked.

#if !hasFeature(Embedded)

public enum Asm {
    /// Wraps AML in a definition block header with a valid checksum.
    public static func table(_ sig: [UInt8], revision: UInt8, _ aml: [UInt8]) -> [UInt8] {
        precondition(sig.count == 4, "table signature is four bytes")
        var t: [UInt8] = []
        t.append(contentsOf: sig)
        t.append(contentsOf: le32(UInt32(exactly: 36 + aml.count)!))
        t.append(revision)
        t.append(0)
        t.append(contentsOf: Array("ABYSS ".utf8))
        t.append(contentsOf: Array("TESTTABL".utf8))
        t.append(contentsOf: le32(1))
        t.append(contentsOf: Array("ABYS".utf8))
        t.append(contentsOf: le32(1))
        t.append(contentsOf: aml)
        fixChecksum(&t)
        return t
    }

    public static func fixChecksum(_ t: inout [UInt8]) {
        if t.count < 36 { return }
        t[9] = 0
        var sum: UInt8 = 0
        for b in t { sum = sum &+ b }
        t[9] = 0 &- sum
    }

    /// Encodes a package length for a body of `n` bytes (the length includes
    /// its own encoding).
    public static func pkgLen(_ n: Int) -> [UInt8] {
        if n + 1 < 0x40 { return [UInt8(exactly: n + 1)!] }
        for extra in 1...3 {
            let total = n + 1 + extra
            if total < 1 << (4 + 8 * extra) {
                var v: [UInt8] = [UInt8(exactly: (extra << 6) | (total & 0xf))!]
                for i in 0..<extra {
                    v.append(UInt8(exactly: (total >> (4 + 8 * i)) & 0xff)!)
                }
                return v
            }
        }
        preconditionFailure("package too large")
    }

    /// `op PkgLength body`.
    public static func pkg(_ op: [UInt8], _ body: [UInt8]) -> [UInt8] {
        op + pkgLen(body.count) + body
    }

    /// Concatenates byte pieces.
    public static func cat(_ parts: [[UInt8]]) -> [UInt8] {
        var out: [UInt8] = []
        for p in parts { out.append(contentsOf: p) }
        return out
    }

    /// A `NameString` for ASL text such as `\_SB.PCI0` or `FOO`.
    public static func name(_ s: String) -> [UInt8] {
        var v: [UInt8] = []
        var rest = Array(s.utf8)[...]
        if rest.first == UInt8(ascii: "\\") {
            v.append(UInt8(ascii: "\\"))
            rest = rest.dropFirst()
        }
        while rest.first == UInt8(ascii: "^") {
            v.append(UInt8(ascii: "^"))
            rest = rest.dropFirst()
        }
        var segs: [ArraySlice<UInt8>] = []
        if !rest.isEmpty {
            segs = rest.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        }
        switch segs.count {
        case 0: v.append(0)
        case 1: break
        case 2: v.append(0x2e)
        case let n:
            v.append(0x2f)
            v.append(UInt8(exactly: n)!)
        }
        for s in segs {
            var seg: [UInt8] = [0x5F, 0x5F, 0x5F, 0x5F]
            precondition(s.count <= 4, "name segment longer than four bytes")
            for (i, b) in s.enumerated() { seg[i] = b }
            v.append(contentsOf: seg)
        }
        return v
    }

    /// An integer constant in its shortest encoding.
    public static func int(_ v: UInt64) -> [UInt8] {
        switch v {
        case 0: return [0x00]
        case 1: return [0x01]
        case 2...0xff: return [0x0a, UInt8(exactly: v)!]
        case 0x100...0xffff: return [0x0b] + le16(UInt16(exactly: v)!)
        case 0x1_0000...0xffff_ffff: return [0x0c] + le32(UInt32(exactly: v)!)
        default: return [0x0e] + le64(v)
        }
    }

    /// A string constant.
    public static func string(_ s: String) -> [UInt8] {
        [0x0d] + Array(s.utf8) + [0]
    }

    /// `Buffer (n) { bytes }`.
    public static func buffer(_ bytes: [UInt8]) -> [UInt8] {
        pkg([0x11], int(UInt64(bytes.count)) + bytes)
    }

    /// `Package () { elements }`.
    public static func package(_ elems: [[UInt8]]) -> [UInt8] {
        var body: [UInt8] = [UInt8(exactly: elems.count)!]
        for e in elems { body.append(contentsOf: e) }
        return pkg([0x12], body)
    }

    /// `Method (name, args) { body }`.
    public static func method(_ n: String, flags: UInt8, _ body: [UInt8]) -> [UInt8] {
        pkg([0x14], name(n) + [flags] + body)
    }

    /// `Name (name, value)`.
    public static func nameOp(_ n: String, _ value: [UInt8]) -> [UInt8] {
        [0x08] + name(n) + value
    }

    /// `Device (name) { body }`.
    public static func device(_ n: String, _ body: [UInt8]) -> [UInt8] {
        pkg([0x5b, 0x82], name(n) + body)
    }

    /// `Scope (name) { body }`.
    public static func scope(_ n: String, _ body: [UInt8]) -> [UInt8] {
        pkg([0x10], name(n) + body)
    }

    /// `Return (x)`.
    public static func ret(_ x: [UInt8]) -> [UInt8] {
        [0xa4] + x
    }

    /// `Store (src, dst)`.
    public static func store(_ src: [UInt8], _ dst: [UInt8]) -> [UInt8] {
        [0x70] + src + dst
    }

    /// `If (pred) { body }`.
    public static func ifTerm(_ pred: [UInt8], _ body: [UInt8]) -> [UInt8] {
        pkg([0xa0], pred + body)
    }

    /// `Else { body }`.
    public static func elseTerm(_ body: [UInt8]) -> [UInt8] {
        pkg([0xa1], body)
    }

    /// `While (pred) { body }`.
    public static func whileTerm(_ pred: [UInt8], _ body: [UInt8]) -> [UInt8] {
        pkg([0xa2], pred + body)
    }

    public static let local0: UInt8 = 0x60
    public static let arg0: UInt8 = 0x68

    /// `PowerResource (name, level, order) { body }`.
    public static func powerResource(_ n: String, level: UInt8, order: UInt16, _ body: [UInt8]) -> [UInt8] {
        pkg([0x5b, 0x84], name(n) + [level] + le16(order) + body)
    }

    /// `Processor (name, id, pblk, pblk_len) { body }` (the legacy object).
    public static func processor(_ n: String, id: UInt8, _ body: [UInt8]) -> [UInt8] {
        pkg([0x5b, 0x83], name(n) + [id] + le32(0) + [0] + body)
    }

    private static func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)]
    }

    private static func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8),
         UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 24)]
    }

    private static func le64(_ v: UInt64) -> [UInt8] {
        le32(UInt32(truncatingIfNeeded: v)) + le32(UInt32(truncatingIfNeeded: v >> 32))
    }
}

#endif
