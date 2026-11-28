// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/aml/src/value.rs (9a63d8e).
//
// Data values (ACPI 6.5 §19.3.5): integers, strings, buffers, packages,
// and references, with the implicit and explicit conversions between
// them (§19.3.5.7).
//
// Values have copy semantics: storing a package copies it. References to
// storage (`RefOf`, `Index`) name a location rather than sharing an
// object, which keeps every value plain owned data.
//
// Behavior reference: `sys/contrib/dev/acpica/components/executer/exconvrt.c`
// (observable conversion results: string forms of integers and buffers).
//
// Differences from Rust:
// - `Value`, `Location` and `Reference` own `UniqueArray`s, `TryArray` payloads (`Value.buffer`, `Value.package`) and `Boxed` cells (a one-element `TryArray`: see `Boxed`), so they are
//   `~Copyable` (PORTING_SPEC §4.3-4.4). Rust's `.clone()` is `clone()` (deep, infallible: an
//   allocation failure traps, as in Aml.swift; the `Buffer` and `Package` clones copy into
//   `TryArray`s and trap on a failed reserve, as Rust's `Vec::clone` aborts).
// - `Value.buffer` is a `TryArray<UInt8>` and `Value.package` a `TryArray<Value>`: Rust's
//   interp/exec.rs (lib/aml#3) `try_reserve`s both, so by ADR-0009 they are `TryArray`s from this
//   declaring slice. `toBuffer` returns a `TryArray<UInt8>` for the same reason (its result becomes
//   a `Value.buffer`); its own allocation traps on failure, as Rust's infallible `Vec` push does. Rust's derived `PartialEq` is `Equatable`
//   on borrowed values (SE-0499). `Value`'s `Default` is `Value.uninitialized`.
// - `String` is `UniqueArray<UInt8>` of UTF-8 (AML strings are ASCII: `stringFromBytes` maps
//   anything else to `?`). `as_str` is `stringBytes` (a `Span<UInt8>`), `as_buffer` is
//   `bufferBytes`, `as_package` is `packageElements`. The conversions return fresh
//   arrays, as `Vec`/`String` were returned: `toBuffer` a `TryArray<UInt8>`, `toAmlString` a `UniqueArray<UInt8>`.
// - The derived `Debug` of `Value`, `IntWidth`, `ObjectType`, `Location` and `Reference` is dropped: nothing in this slice prints a value (tests that
//   format one in an assertion message use the borrowed value itself).
// - `ObjectType.from_u8` is `init?(rawValue:)`, since the codes are the raw values.
// - `str::trim_start` trims Unicode `White_Space`: `trimmedStart` decodes the UTF-8 for it.
// - `buffer_to_int` reads the first bytes with an explicit loop instead of `from_le_bytes`.

import Alloc
import Fmt

/// Integer width, set by the DSDT's revision (ACPI 6.5 §19.6.29): 32 bits
/// for revisions below 2, otherwise 64.
public enum IntWidth: Sendable, Equatable, BitwiseCopyable {
    /// 32-bit integers.
    case w32
    /// 64-bit integers.
    case w64

    /// All ones at this width (the `Ones` constant).
    public var ones: UInt64 {
        switch self {
        case .w32: return 0xffff_ffff
        case .w64: return UInt64.max
        }
    }

    /// Truncates `v` to this width.
    public func mask(_ v: UInt64) -> UInt64 { v & ones }

    /// Bytes in an integer.
    public var bytes: Int {
        switch self {
        case .w32: return 4
        case .w64: return 8
        }
    }

    /// Bits in an integer.
    public var bits: UInt32 {
        switch self {
        case .w32: return 32
        case .w64: return 64
        }
    }
}

/// `Box<T>`: one heap cell, owned, built on `Alloc.TryArray` (a one-element array), as Rust's `Box` is
/// one cell. `UniqueBox` is not used: a `~Copyable` enum that reaches itself through `UniqueBox`
/// (`Location`, `Value`) sends Swift 6.4.0's Embedded compile into unbounded growth
/// (`MandatoryPerformanceOptimizations`, over 8 GB; tools/probes/README.md, shared-array section).
/// `Box::new` aborts on allocation failure, so `init` traps. `init` delegates to a static factory:
/// a `fatalError` path inside an `init` that has built `self` makes 6.4.0 Embedded IRGen assert
/// (`hasValidSignatureForEmbedded`) on `TryArray<Location>`'s deinit.
typealias Boxed<T: ~Copyable> = TryArray<T>

extension TryArray where Element: ~Copyable {
    /// `Box::new`.
    init(_ value: consuming Element) {
        self = Self.boxing(value)
    }

    private static func boxing(_ value: consuming Element) -> Self {
        var cell = TryArray<Element>()
        do { try cell.reserveExact(1) } catch { fatalError("Box: out of memory") }
        cell.append(value)
        return cell
    }

    /// `*box`.
    var value: Element {
        _read { yield span[0] }
    }
}

/// A storage location: what a reference points at.
enum Location: ~Copyable {
    /// A namespace object.
    case node(NodeId)
    /// A method local of the frame with this id.
    case local(UInt32, UInt8)
    /// A method argument of the frame with this id.
    case arg(UInt32, UInt8)
    /// An element of the package, buffer, or string at a location.
    case index(Boxed<Location>, Int)
    /// An element of a temporary value; writes to it are discarded with
    /// the temporary.
    case tempIndex(Boxed<Value>, Int)
    /// A temporary value (the source of a buffer field over an expression).
    case temp(Boxed<Value>)
    /// The Debug object.
    case debug

    /// Rust's `.clone()`.
    func clone() -> Location {
        switch self {
        case .node(let n): return .node(n)
        case .local(let f, let i): return .local(f, i)
        case .arg(let f, let i): return .arg(f, i)
        case .index(let b, let i): return .index(Boxed(b.value.clone()), i)
        case .tempIndex(let b, let i): return .tempIndex(Boxed(b.value.clone()), i)
        case .temp(let b): return .temp(Boxed(b.value.clone()))
        case .debug: return .debug
        }
    }
}

extension Location: Equatable {
    static func == (a: borrowing Location, b: borrowing Location) -> Bool {
        switch a {
        case .node(let x):
            switch b {
            case .node(let y): return x == y
            default: return false
            }
        case .local(let f, let i):
            switch b {
            case .local(let g, let j): return f == g && i == j
            default: return false
            }
        case .arg(let f, let i):
            switch b {
            case .arg(let g, let j): return f == g && i == j
            default: return false
            }
        case .index(let x, let i):
            switch b {
            case .index(let y, let j): return i == j && x.value == y.value
            default: return false
            }
        case .tempIndex(let x, let i):
            switch b {
            case .tempIndex(let y, let j): return i == j && x.value == y.value
            default: return false
            }
        case .temp(let x):
            switch b {
            case .temp(let y): return x.value == y.value
            default: return false
            }
        case .debug:
            switch b {
            case .debug: return true
            default: return false
            }
        }
    }
}

/// A reference to a storage location, made by `RefOf`, `CondRefOf`, or
/// `Index`.
public struct Reference: ~Copyable {
    var location: Location

    init(_ location: consuming Location) { self.location = location }

    /// Rust's `.clone()`.
    public func clone() -> Reference { Reference(location.clone()) }

    /// The namespace object referred to, if this is a reference to one.
    public var node: NodeId? {
        switch location {
        case .node(let n): return n
        default: return nil
        }
    }
}

extension Reference: Equatable {
    public static func == (a: borrowing Reference, b: borrowing Reference) -> Bool {
        a.location == b.location
    }
}

/// An AML data value.
public enum Value: ~Copyable {
    /// No value yet (a fresh local, an absent return value).
    case uninitialized
    /// An integer, already truncated to the integer width.
    case integer(UInt64)
    /// An ASCII string, as UTF-8 bytes.
    case string(UniqueArray<UInt8>)
    /// A byte buffer.
    case buffer(TryArray<UInt8>)
    /// A package of values.
    case package(TryArray<Value>)
    /// A reference to a location.
    case reference(Reference)
    /// A name inside a package, resolved when it is used: the scope the
    /// package was created in and the name as written.
    case name(NodeId, NameString)

    /// Rust's `.clone()`: a deep copy.
    public func clone() -> Value {
        switch self {
        case .uninitialized: return .uninitialized
        case .integer(let v): return .integer(v)
        case .string(let s): return .string(s.clone())
        case .buffer(let b): return .buffer(TryArray<UInt8>.copyingOrTrapping(b.span))
        case .package(let p):
            var out = TryArray<Value>()
            do { try out.reserveExact(p.count) } catch { fatalError("Value.clone: out of memory") }
            var i = 0
            while i < p.count {
                out.append(p.span[i].clone())
                i += 1
            }
            return .package(out)
        case .reference(let r): return .reference(r.clone())
        case .name(let n, let s): return .name(n, s.clone())
        }
    }
}

/// `Vec<Value>`'s `==` (`TryArray`'s is for `Copyable` elements only).
private func packagesEqual(_ a: Span<Value>, _ b: Span<Value>) -> Bool {
    if a.count != b.count { return false }
    var i = 0
    while i < a.count {
        if a[i] != b[i] { return false }
        i += 1
    }
    return true
}

extension TryArray where Element == UInt8 {
    /// A copy of `s` (`to_vec()`): Rust's `Vec` allocation aborts, so a failed reserve traps.
    static func copyingOrTrapping(_ s: Span<UInt8>) -> TryArray<UInt8> {
        var out = TryArray<UInt8>()
        do { try out.append(copying: s) } catch { fatalError("Vec<u8>: out of memory") }
        return out
    }
}

extension Value: Equatable {
    public static func == (a: borrowing Value, b: borrowing Value) -> Bool {
        switch a {
        case .uninitialized:
            switch b {
            case .uninitialized: return true
            default: return false
            }
        case .integer(let x):
            switch b {
            case .integer(let y): return x == y
            default: return false
            }
        case .string(let x):
            switch b {
            case .string(let y): return x == y
            default: return false
            }
        case .buffer(let x):
            switch b {
            case .buffer(let y): return x == y
            default: return false
            }
        case .package(let x):
            switch b {
            case .package(let y): return packagesEqual(x.span, y.span)
            default: return false
            }
        case .reference(let x):
            switch b {
            case .reference(let y): return x == y
            default: return false
            }
        case .name(let n, let x):
            switch b {
            case .name(let m, let y): return n == m && x == y
            default: return false
            }
        }
    }
}

/// Object type codes returned by `ObjectType` (ACPI 6.5 §19.6.97).
public enum ObjectType: UInt8, Sendable, Equatable, BitwiseCopyable {
    /// Uninitialized.
    case uninitialized = 0
    /// Integer.
    case integer = 1
    /// String.
    case string = 2
    /// Buffer.
    case buffer = 3
    /// Package.
    case package = 4
    /// Field unit.
    case fieldUnit = 5
    /// Device.
    case device = 6
    /// Event.
    case event = 7
    /// Control method.
    case method = 8
    /// Mutex.
    case mutex = 9
    /// Operation region.
    case region = 10
    /// Power resource.
    case powerResource = 11
    /// Processor (deprecated).
    case processor = 12
    /// Thermal zone.
    case thermalZone = 13
    /// Buffer field.
    case bufferField = 14
    /// DDB handle.
    case ddbHandle = 15
    /// The Debug object.
    case debug = 16
}

extension Value {
    /// The `ObjectType` of this value (references report as uninitialized
    /// here; the interpreter follows them first).
    public var objectType: ObjectType {
        switch self {
        case .uninitialized: return .uninitialized
        case .reference: return .uninitialized
        case .name: return .uninitialized
        case .integer: return .integer
        case .string: return .string
        case .buffer: return .buffer
        case .package: return .package
        }
    }

    /// The integer, if this is one.
    public var asInteger: UInt64? {
        switch self {
        case .integer(let v): return v
        default: return nil
        }
    }

    /// The string's bytes, if this is a string.
    public var stringBytes: Span<UInt8>? {
        @_lifetime(borrow self)
        get {
            switch self {
            case .string(let s): return s.span
            default: return nil
            }
        }
    }

    /// The buffer bytes, if this is a buffer.
    public var bufferBytes: Span<UInt8>? {
        @_lifetime(borrow self)
        get {
            switch self {
            case .buffer(let b): return b.span
            default: return nil
            }
        }
    }

    /// The elements, if this is a package.
    public var packageElements: Span<Value>? {
        @_lifetime(borrow self)
        get {
            switch self {
            case .package(let p): return p.span
            default: return nil
            }
        }
    }

    /// Implicit conversion to an integer (§19.3.5.7): strings are read as
    /// hexadecimal up to the first non-hex character; buffers supply their
    /// first integer-width bytes, little endian.
    ///
    /// - Throws: `AmlError.typeMismatch` for packages, references, and uninitialized
    ///   values.
    public func toInteger(_ w: IntWidth) throws(AmlError) -> UInt64 {
        switch self {
        case .integer(let v): return w.mask(v)
        case .string(let s):
            let span = s.span
            return w.mask(parseHexPrefix(span.extracting(trimmedStart(span)..<span.count)))
        case .buffer(let b): return bufferToInt(b.span, w)
        default: throw .typeMismatch
        }
    }

    /// Implicit conversion to a buffer: an integer's bytes (little endian,
    /// integer width), a string's bytes plus its NUL terminator.
    ///
    /// - Throws: `AmlError.typeMismatch` for packages, references, and uninitialized
    ///   values.
    public func toBuffer(_ w: IntWidth) throws(AmlError) -> TryArray<UInt8> {
        switch self {
        case .integer(let v):
            var out = TryArray<UInt8>()
            do { try out.reserveExact(w.bytes) } catch { fatalError("toBuffer: out of memory") }
            var i = 0
            while i < w.bytes {
                out.append(UInt8(truncatingIfNeeded: v >> UInt64(8 * i)))
                i += 1
            }
            return out
        case .string(let s):
            var out = TryArray<UInt8>()
            do { try out.reserve(s.count + 1) } catch { fatalError("toBuffer: out of memory") }
            do { try out.append(copying: s.span) } catch { fatalError("toBuffer: out of memory") }
            out.append(0)
            return out
        case .buffer(let b): return TryArray<UInt8>.copyingOrTrapping(b.span)
        default: throw .typeMismatch
        }
    }

    /// Implicit conversion to a string: an integer as fixed-width upper-case
    /// hexadecimal, a buffer as space-separated `0xNN` bytes.
    ///
    /// - Throws: `AmlError.typeMismatch` for packages, references, and uninitialized
    ///   values.
    public func toAmlString(_ w: IntWidth) throws(AmlError) -> UniqueArray<UInt8> {
        switch self {
        case .integer(let v):
            var s = UniqueArray<UInt8>()
            s.write(w.mask(v), .upperHex(pad: w.bytes * 2))
            return s
        case .string(let s): return s.clone()
        case .buffer(let b): return joinBytes(b.span, " ", hex: true)
        default: throw .typeMismatch
        }
    }
}

/// The offset after leading Unicode `White_Space` (Rust's `str::trim_start`).
func trimmedStart(_ s: Span<UInt8>) -> Int {
    var i = 0
    while i < s.count {
        let c = s[i]
        if c == 0x20 || (c >= 0x09 && c <= 0x0D) {
            i += 1
        } else if c == 0xC2, i + 1 < s.count, s[i + 1] == 0x85 || s[i + 1] == 0xA0 {
            i += 2  // U+0085, U+00A0
        } else if c == 0xE1, i + 2 < s.count, s[i + 1] == 0x9A, s[i + 2] == 0x80 {
            i += 3  // U+1680
        } else if c == 0xE2, i + 2 < s.count, s[i + 1] == 0x80,
                  (s[i + 2] >= 0x80 && s[i + 2] <= 0x8A) || s[i + 2] == 0xA8 || s[i + 2] == 0xA9
                    || s[i + 2] == 0xAF {
            i += 3  // U+2000..U+200A, U+2028, U+2029, U+202F
        } else if c == 0xE2, i + 2 < s.count, s[i + 1] == 0x81, s[i + 2] == 0x9F {
            i += 3  // U+205F
        } else if c == 0xE3, i + 2 < s.count, s[i + 1] == 0x80, s[i + 2] == 0x80 {
            i += 3  // U+3000
        } else {
            break
        }
    }
    return i
}

/// The value of an ASCII digit in `radix` (Rust's `char::to_digit` of a byte), or `nil`.
private func digit(_ c: UInt8, radix: UInt8) -> UInt64? {
    var d: UInt8
    if c >= 0x30 && c <= 0x39 {
        d = c - 0x30
    } else if c >= 0x61 && c <= 0x7A {
        d = c - 0x61 + 10
    } else if c >= 0x41 && c <= 0x5A {
        d = c - 0x41 + 10
    } else {
        return nil
    }
    return d < radix ? UInt64(d) : nil
}

/// Reads hexadecimal digits up to the first character that is not one.
func parseHexPrefix(_ s: Span<UInt8>) -> UInt64 {
    var i = 0
    if s.count >= 2 && s[0] == 0x30 && (s[1] == 0x78 || s[1] == 0x58) { i = 2 }
    var v: UInt64 = 0
    while i < s.count {
        guard let d = digit(s[i], radix: 16) else { break }
        v = (v &<< 4) | d
        i += 1
    }
    return v
}

/// Reads decimal digits up to the first character that is not one.
func parseDecPrefix(_ s: Span<UInt8>) -> UInt64 {
    var v: UInt64 = 0
    var i = 0
    while i < s.count {
        guard let d = digit(s[i], radix: 10) else { break }
        v = v &* 10 &+ d
        i += 1
    }
    return v
}

func bufferToInt(_ b: Span<UInt8>, _ w: IntWidth) -> UInt64 {
    let n = min(b.count, w.bytes)
    var v: UInt64 = 0
    var i = 0
    while i < n {
        v |= UInt64(b[i]) << UInt64(8 * i)
        i += 1
    }
    return v
}

/// Formats bytes as `0xNN` (hex) or decimal, joined by `sep`.
func joinBytes(_ b: Span<UInt8>, _ sep: StaticString, hex: Bool) -> UniqueArray<UInt8> {
    var s = UniqueArray<UInt8>()
    var i = 0
    while i < b.count {
        if i > 0 { s.write(sep) }
        if hex {
            s.write("0x")
            s.write(b[i], .upperHex(pad: 2))
        } else {
            s.write(b[i])
        }
        i += 1
    }
    return s
}

/// Makes an AML string from bytes, replacing anything outside ASCII.
func stringFromBytes(_ b: Span<UInt8>) -> UniqueArray<UInt8> {
    var out = UniqueArray<UInt8>(capacity: b.count)
    var i = 0
    while i < b.count {
        out.append(b[i] < 0x80 ? b[i] : 0x3F)
        i += 1
    }
    return out
}
