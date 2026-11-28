// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/aml/src/lib.rs (9a63d8e).
//
// An ACPI Machine Language interpreter (ACPI 6.5 §5.3, §19, §20).
//
// The design runs in four layers, each usable on its own:
//
// 1. **Parse**: a bounds-checked cursor reads AML with every length checked
//    against the innermost enclosing package, so no corrupt `PkgLength`
//    can reach outside its scope.
// 2. **Namespace**: a tree of named objects in an arena addressed by
//    generational `NodeId`s, with the spec's upward search rule for
//    single-segment names. Several tables (the DSDT, then SSDTs) load into
//    one namespace.
// 3. **Interpreter**: `Interpreter` executes AML directly from table
//    bytes. Loading a table runs its module-level code; method bodies are
//    kept as byte ranges and parsed when invoked. Values are plain owned
//    data (`Value`); references name storage locations.
// 4. **Host**: operation regions, timing, notifications, and the global
//    lock go through the `Host` protocol, which the kernel implements and
//    host tests fake.
//
// On top sit `resource` (decoding `_CRS`-style templates) and the device
// queries on `Interpreter` (`_HID`, `_CID`, `_UID`, `_ADR`, `_STA`,
// `_CRS`, `_PRT`, `_DEP`) that the ACPI bus uses.
//
// AML is firmware input and untrusted. Malformed or hostile AML produces an
// `AmlError`, never a trap: recursion, method calls, `While` loops, and
// object sizes are all bounded (see `Limits`).
//
// Behavior reference: `sys/dev/acpica/` (how FreeBSD configures and uses
// its interpreter: slack mode, `_OSI`, `_REV`), and the observable
// behavior of `sys/contrib/dev/acpica/` where the specification is loose.
//
// Differences from Rust (this slice: lib.rs, name.rs, value.rs, namespace.rs, host.rs, asm.rs):
// - `#![forbid(unsafe_code)]` is a ceiling of zero `unsafe` in this module.
// - `Error` is `AmlError`: inside the module a type named `Error` would hide `Swift.Error`.
// - `Error` was `Clone`: `AmlError` is `BitwiseCopyable`, so the text payloads
//   (`Undefined(String)` and the four `&'static str` ones) are an `ErrorText`: up to
//   `ErrorText.capacity` UTF-8 bytes held inline, cut short (never trapping) beyond that.
//   It is `ExpressibleByStringLiteral`, so `throw .invalidValue("field update rule")` reads as
//   in Rust. The longest message the baseline writes is 41 bytes; a path in `undefined` longer
//   than the capacity is truncated.
// - Rust's `mod device; mod interp; mod stream; pub mod resource` belong to later slices
//   (lib/aml#2 and after). `pub mod asm` (compiled under `cfg(test)` or the `asm` feature) is
//   `Asm`, compiled in every host build and absent from Embedded builds.
// - Vec/String/Box/Arc have no ARC-free Swift form that is also `Clone`, so `Value`,
//   `NameString`, `AmlPath` and `Reference` are `~Copyable` with an explicit `clone()` where
//   Rust's `.clone()` is used (docs/PORTING_SPEC.md §4.3-4.4); see each file's header.
// - Rust's `try_reserve` -> `Error::NoMemory` in `Namespace.add` is `Alloc.TryArray.reserve` (a
//   `Vec` that is ever try_reserved, in any slice, is a `TryArray` from its declaring slice:
//   ALLOC.md §3, ADR-0009). The TryArrays here are `Namespace.slots`, each node's `children`,
//   `NameString.segs` (stream.rs, lib/aml#2, `try_reserve_exact`), `Value.buffer` and
//   `Value.package` (exec.rs, lib/aml#3, `try_reserve`); lib/aml#2 and #3 add those reserves, this
//   slice only declares the types. The other `Vec`s (`AmlPath.segments`, strings) are
//   `UniqueArray`s, whose growth traps; the `NoMemory` from a count that does not fit `u32` is kept.

import Fmt

/// A short text carried by an error: a name, or the reason a field or table was rejected.
/// Held inline in `capacity` bytes, so errors need no allocation; longer text is cut.
public struct ErrorText: Sendable, Equatable, BitwiseCopyable, ExpressibleByStringLiteral, TextOutput {
    /// The most bytes kept.
    public static var capacity: Int { 96 }

    private var bytes: InlineArray<96, UInt8>
    private var stored: UInt8

    /// Empty text.
    public init() {
        bytes = InlineArray(repeating: 0)
        stored = 0
    }

    public init(stringLiteral text: StaticString) {
        self.init()
        write(text)
    }

    /// The text of any report (`format!("{x}")`).
    public init(_ value: borrowing some Reportable & ~Copyable) {
        self.init()
        value.report(to: &self)
    }

    /// The number of bytes held.
    public var count: Int { Int(stored) }

    /// The `i`th byte, `0 <= i < count`.
    public subscript(i: Int) -> UInt8 {
        precondition(i >= 0 && i < count, "ErrorText index out of range")
        return bytes[i]
    }

    public mutating func write(utf8: Span<UInt8>) {
        var i = 0
        while i < utf8.count && Int(stored) < 96 {
            bytes[Int(stored)] = utf8[i]
            stored += 1
            i += 1
        }
    }

    public static func == (a: ErrorText, b: ErrorText) -> Bool {
        if a.stored != b.stored { return false }
        var i = 0
        while i < Int(a.stored) {
            if a.bytes[i] != b.bytes[i] { return false }
            i += 1
        }
        return true
    }
}

extension ErrorText: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        var i = 0
        while i < count {
            out.write(byte: bytes[i])
            i += 1
        }
    }
}

extension ErrorText {
    /// Writes the text as Rust's `Debug` for `str` does: in double quotes, with tab, CR, LF,
    /// NUL, backslash and the quote escaped (`'` is not escaped in a `str`). Payloads are
    /// ASCII; any other byte is written as `\\u{xx}`.
    func reportQuoted(to out: inout some TextOutput & ~Copyable) {
        out.write(byte: 0x22)
        var i = 0
        while i < count {
            let b = bytes[i]
            switch b {
            case 0x22, 0x5C: out.write(byte: 0x5C); out.write(byte: b)
            case 0x09: out.write("\\t")
            case 0x0A: out.write("\\n")
            case 0x0D: out.write("\\r")
            case 0x00: out.write("\\0")
            case 0x20...0x7E: out.write(byte: b)
            default:
                // Non-ASCII or control: Rust writes `\u{..}` per scalar; payloads here are
                // ASCII, so a byte outside printable ASCII is written as `\u{xx}`.
                out.write("\\u{")
                if b >= 0x10 { out.write(byte: b >> 4 < 10 ? 0x30 + (b >> 4) : 0x57 + (b >> 4)) }
                out.write(byte: b & 15 < 10 ? 0x30 + (b & 15) : 0x57 + (b & 15))
                out.write("}")
            }
            i += 1
        }
        out.write(byte: 0x22)
    }
}

/// Why AML could not be loaded or evaluated.
public enum AmlError: Error, Sendable, Equatable, BitwiseCopyable {
    /// The AML ended in the middle of a term.
    case unexpectedEnd
    /// A package length is malformed or reaches outside its scope.
    case badPkgLength
    /// A malformed name.
    case invalidName
    /// An opcode that is not valid here (extended opcodes as `0x5Bxx`).
    case invalidOpcode(UInt16)
    /// A field holds a value the spec does not allow.
    case invalidValue(ErrorText)
    /// A name that AML referred to does not exist.
    case undefined(ErrorText)
    /// A lookup by the caller found nothing.
    case notFound
    /// A named object with this name already exists.
    case alreadyExists
    /// An operand has the wrong type.
    case typeMismatch
    /// The target cannot be stored to.
    case invalidTarget
    /// An index past the end of a package, buffer, or string.
    case indexOutOfBounds
    /// A buffer field or `CreateField` reaches past its buffer.
    case bufferLimit
    /// A field access reaches past its operation region.
    case regionLimit
    /// A GPIO or serial-bus field has no `Connection`.
    case noConnection
    /// Division or modulo by zero.
    case divideByZero
    /// A `While` loop ran past its iteration or time limit.
    case loopLimit
    /// Nesting too deep: past `Limits.maxDepth` levels or `Limits.stackBudget` bytes of stack.
    case depthLimit
    /// Method calls nested deeper than `Limits.maxCallDepth`.
    case callDepth
    /// A name that is not a method was invoked.
    case notAMethod
    /// More arguments than a method can take.
    case tooManyArgs
    /// An uninitialized local or argument was read (outside slack mode).
    case uninitialized
    /// A mutex was acquired below the current sync level.
    case mutexOrder
    /// A mutex that is not held was released.
    case mutexNotOwned
    /// A reference outlived what it refers to.
    case danglingReference
    /// An object larger than `Limits.maxObjectSize`, or allocation failed.
    case noMemory
    /// A host operation failed.
    case host(HostError)
    /// A feature this interpreter does not provide.
    case unsupported(ErrorText)
    /// A table header, length, or checksum is wrong.
    case badTable(ErrorText)
    /// A resource template is malformed.
    case badResource(ErrorText)
    /// An interpreter invariant failed (a bug, reported rather than panicking).
    case `internal`
}

// Rust derives `Debug` for `Error`, and tests format it (`{e:?}`): a hand-written report.
extension AmlError: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .unexpectedEnd: out.write("UnexpectedEnd")
        case .badPkgLength: out.write("BadPkgLength")
        case .invalidName: out.write("InvalidName")
        case .invalidOpcode(let op): out.write("InvalidOpcode("); out.write(op); out.write(")")
        case .invalidValue(let t): out.write("InvalidValue("); t.reportQuoted(to: &out); out.write(")")
        case .undefined(let t): out.write("Undefined("); t.reportQuoted(to: &out); out.write(")")
        case .notFound: out.write("NotFound")
        case .alreadyExists: out.write("AlreadyExists")
        case .typeMismatch: out.write("TypeMismatch")
        case .invalidTarget: out.write("InvalidTarget")
        case .indexOutOfBounds: out.write("IndexOutOfBounds")
        case .bufferLimit: out.write("BufferLimit")
        case .regionLimit: out.write("RegionLimit")
        case .noConnection: out.write("NoConnection")
        case .divideByZero: out.write("DivideByZero")
        case .loopLimit: out.write("LoopLimit")
        case .depthLimit: out.write("DepthLimit")
        case .callDepth: out.write("CallDepth")
        case .notAMethod: out.write("NotAMethod")
        case .tooManyArgs: out.write("TooManyArgs")
        case .uninitialized: out.write("Uninitialized")
        case .mutexOrder: out.write("MutexOrder")
        case .mutexNotOwned: out.write("MutexNotOwned")
        case .danglingReference: out.write("DanglingReference")
        case .noMemory: out.write("NoMemory")
        case .host(let e): out.write("Host("); out.write(e); out.write(")")
        case .unsupported(let t): out.write("Unsupported("); t.reportQuoted(to: &out); out.write(")")
        case .badTable(let t): out.write("BadTable("); t.reportQuoted(to: &out); out.write(")")
        case .badResource(let t): out.write("BadResource("); t.reportQuoted(to: &out); out.write(")")
        case .internal: out.write("Internal")
        }
    }
}
