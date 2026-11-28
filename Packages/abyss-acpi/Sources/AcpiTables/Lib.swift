// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/acpi-tables/src/lib.rs (9a63d8e).
//
// ACPI static tables (ACPI 6.5 §5.2): finding tables from the RSDP, and
// parsing the ones early boot needs.
//
// Firmware tables are untrusted input: every length is checked against the
// bytes actually readable, every checksum is verified, and malformed tables
// produce an `AcpiError`. Table memory is reached through `PhysMem`, so the
// same code runs in the loader (identity mapped), the kernel (DMAP), and
// host tests (a byte vector).
//
// Each table module has a `parse(_:)` that checks the signature; the parsed
// views borrow the table bytes. Structure lists are iterators whose `next()`
// throws: a malformed entry throws an error rather than panicking or looping
// forever.
//
// Behavior reference: `sys/dev/acpica/acpi.c` (table discovery),
// `sys/dev/uart/uart_cpu_acpi.c` (SPCR/DBG2 console selection),
// `sys/x86/acpica/madt.c` (MADT), `sys/dev/acpica/acpi_pxm.c` (SRAT/SLIT),
// `sys/dev/acpica/acpi_hpet.c` (HPET), `sys/arm/arm/generic_timer.c` (GTDT),
// `sys/dev/pci/pci_host_generic_acpi.c` (MCFG), `sys/arm64/acpica/acpi_iort.c`
// (IORT).
//
// Differences from Rust (they hold for every file of the module):
// - Borrowed views. `&'a [u8]` is `Span<UInt8>`, so `Sdt` and every parsed view are
//   `~Escapable`: they cannot outlive the memory they were read from, which is the
//   point of Rust's `'a`. `PhysMem` is `~Escapable` too, and `bytes(at:length:)`
//   returns a span that copies its lifetime from the memory value (Rust's 'a). A
//   conformer that hands out spans over physical memory (identity mapping, DMAP)
//   creates them with `unsafe` in its own module; this module has none.
// - Iterators. Rust's `Iterator<Item = Result<T, Error>>` is a struct with
//   `mutating func next() throws(AcpiError) -> T?`: `nil` ends the walk, a throw is
//   one `Err` item. Where Rust ends the walk after the first error, so does `next()`
//   (it returns `nil` afterwards); `Tables.iter()` keeps going after a bad entry,
//   as Rust does. Swift's `IteratorProtocol` cannot yield `~Escapable` items, so
//   these are not `Sequence`s.
// - `Error` is `AcpiError` (it would shadow `Swift.Error`). `[u8; 4]` signatures are
//   `Signature`. `Malformed(&'static str)` carries a `Malformed` value (an id plus the
//   message), because `StaticString` is not `Equatable` and reading one needs
//   `unsafe`; two values are equal when their ids are. The ids are assigned in
//   `AcpiError.swift`.
// - Derived `Debug` is a hand-written `Reportable` on the types the baseline prints:
//   `AcpiError` (with `Signature` and `Malformed`), `UartKind` and `AddressSpace`
//   (kernel/src/acpi.rs, boot/loader-efi/src/devices.rs). The others are never
//   formatted, so they have none. Derived `PartialEq`/`Eq` stay as `Equatable`;
//   where the type holds a slice it compares the bytes' contents, as Rust does.
// - Lifetimes and statics. A `~Escapable` value can live in a global on 6.4.0 when it is
//   built with an `@_lifetime(immortal)` initialiser (probe in the status file): a
//   conformer of `PhysMem` for the DMAP has one, and `Tables(mem:rsdp:)` copies its
//   lifetime, so `nonisolated(unsafe) var tables: Tables<DmapMem>?` works. Generic
//   holders such as a `Once<T>` need `T: Escapable`, so the kernel keeps its own
//   optional global instead of Rust's `Once<Option<Tables<'static, _>>>`.
// - Field tuples-structs like `FadtFlags(pub u32)` are structs with a `rawValue`.
//   `const fn` accessors and `Option`-returning methods without arguments are
//   computed properties.
// - `PhysMem.bytes(at:length:)` is trusted to return `length` bytes, as in Rust, which uses
//   whatever it returns. `Sdt.read` treats a span shorter than the 36-byte header as
//   `.unreachable`, where Rust would index out of range and panic; a span between 36
//   and `length - 1` bytes is accepted and checksummed as it is, as in Rust.
// - `console_uart` is not here: it calls `spcr.parse`, which lives in slice
//   lib/acpi-tables#2. That slice adds it (extension of `Tables`, with `SerialPort`
//   and `UartKind` from this file).
// - Rust's `Tables` derives `Copy`; this one is copyable when `M` is. `Tables.mem()`
//   and `Tables.xsdt()` are the stored properties `mem` and `xsdt`.
// - `SpanMemory` is new: a `PhysMem` over a span, for tests.

import Fmt

/// Read access to physical memory holding ACPI tables.
public protocol PhysMem: ~Escapable {
    /// The `length` bytes at physical address `pa`, or `nil` if they cannot be
    /// reached.
    @_lifetime(copy self)
    func bytes(at pa: UInt64, length: Int) -> Span<UInt8>?
}

/// Memory that is a span of bytes: byte `i` is at physical address `base + i`. For host
/// tests and for tables already copied into a buffer (Rust uses a byte vector). This is an
/// addition: Rust's test utilities have their own.
public struct SpanMemory: PhysMem, ~Escapable {
    private let image: Span<UInt8>
    private let base: UInt64

    @_lifetime(copy image)
    public init(_ image: Span<UInt8>, base: UInt64 = 0) {
        self.image = image
        self.base = base
    }

    @_lifetime(copy self)
    public func bytes(at pa: UInt64, length: Int) -> Span<UInt8>? {
        guard pa >= base, let off = Int(exactly: pa - base) else { return nil }
        // Rust's `start.checked_add(len)?`: a firmware address near `Int.max` is `nil`.
        let (end, overflow) = off.addingReportingOverflow(length)
        guard !overflow else { return nil }
        return image.get(off, end)
    }
}

// MARK: - Byte reads

/// `u16::from_le_bytes` at `off`, or `nil` if the bytes run past the end.
func u16At(_ b: Span<UInt8>, _ off: Int) -> UInt16? {
    guard off >= 0, off <= b.count - 2 else { return nil }
    return UInt16(b[off]) | UInt16(b[off + 1]) << 8
}

/// `u32::from_le_bytes` at `off`, or `nil` if the bytes run past the end.
func u32At(_ b: Span<UInt8>, _ off: Int) -> UInt32? {
    guard off >= 0, off <= b.count - 4 else { return nil }
    return UInt32(b[off]) | UInt32(b[off + 1]) << 8
        | UInt32(b[off + 2]) << 16 | UInt32(b[off + 3]) << 24
}

/// `u64::from_le_bytes` at `off`, or `nil` if the bytes run past the end.
func u64At(_ b: Span<UInt8>, _ off: Int) -> UInt64? {
    guard off >= 0, off <= b.count - 8 else { return nil }
    var v: UInt64 = 0
    var i = 7
    while i >= 0 {
        v = v << 8 | UInt64(b[off + i])
        i -= 1
    }
    return v
}

extension Span where Element == UInt8 {
    /// Rust's `b.get(from..to)`: `nil` unless `from <= to <= count`.
    @_lifetime(copy self)
    func get(_ from: Int, _ to: Int) -> Span<UInt8>? {
        guard from >= 0, from <= to, to <= count else { return nil }
        return extracting(from..<to)
    }

    /// Rust's `b.get(from..)`.
    @_lifetime(copy self)
    func get(from: Int) -> Span<UInt8>? {
        get(from, count)
    }

    /// Rust's `b.get(from..).unwrap_or(&[])`: the bytes from `from`, or none if that is
    /// past the end.
    @_lifetime(copy self)
    func tail(from: Int) -> Span<UInt8> {
        let start = Swift.min(Swift.max(from, 0), count)
        return extracting(start..<count)
    }

    /// Whether both spans hold the same bytes.
    func contentEquals(_ other: Span<UInt8>) -> Bool {
        guard count == other.count else { return false }
        var i = 0
        while i < count {
            if self[i] != other[i] { return false }
            i += 1
        }
        return true
    }
}

private func checksumOk(_ b: Span<UInt8>) -> Bool {
    var sum: UInt8 = 0
    var i = 0
    while i < b.count {
        sum = sum &+ b[i]
        i += 1
    }
    return sum == 0
}

private let rsdpV1Length = 20
private let rsdpV2Length = 36
/// Size of the common table header.
public let headerLength = 36

// MARK: - Sdt

/// A located and checksummed system description table.
public struct Sdt: ~Escapable {
    /// Physical address of the table.
    public let phys: UInt64
    /// The whole table, header included.
    public let bytes: Span<UInt8>

    /// A table of `bytes` read from physical address `phys`. Nothing is checked:
    /// use `read(_:at:)` for firmware input. The bytes must hold at least the
    /// 36-byte header, or the accessors trap.
    @_lifetime(copy bytes)
    public init(phys: UInt64, bytes: Span<UInt8>) {
        self.phys = phys
        self.bytes = bytes
    }

    /// Reads and validates the table at `pa`.
    ///
    /// - Throws: `.unreachable` if the memory cannot be read, `.badLength` or
    ///   `.badChecksum` for a corrupt table.
    @_lifetime(copy mem)
    public static func read<M: PhysMem & ~Escapable>(
        _ mem: M, at pa: UInt64
    ) throws(AcpiError) -> Sdt {
        guard let header = mem.bytes(at: pa, length: headerLength), header.count >= headerLength
        else { throw .unreachable(pa) }
        let sig = Signature(header)
        guard let len32 = u32At(header, 4), let len = Int(exactly: len32) else {
            throw .badLength(sig)
        }
        if len < headerLength {
            throw .badLength(sig)
        }
        guard let bytes = mem.bytes(at: pa, length: len), bytes.count >= headerLength
        else { throw .unreachable(pa) }
        if !checksumOk(bytes) {
            throw .badChecksum(sig)
        }
        return Sdt(phys: pa, bytes: bytes)
    }

    /// The four-byte signature, e.g. `APIC`.
    public var signature: Signature { Signature(bytes) }

    /// The table revision.
    public var revision: UInt8 { bytes[8] }

    /// The OEM ID (six bytes).
    public var oemId: Span<UInt8> {
        @_lifetime(copy self)
        get { bytes.extracting(10..<16) }
    }

    /// The OEM table ID (eight bytes).
    public var oemTableId: Span<UInt8> {
        @_lifetime(copy self)
        get { bytes.extracting(16..<24) }
    }

    /// The OEM revision.
    public var oemRevision: UInt32 {
        UInt32(bytes[24]) | UInt32(bytes[25]) << 8 | UInt32(bytes[26]) << 16
            | UInt32(bytes[27]) << 24
    }

    /// The bytes after the header.
    public var body: Span<UInt8> {
        @_lifetime(copy self)
        get { bytes.extracting(headerLength..<bytes.count) }
    }
}

extension Sdt: Equatable {
    public static func == (a: borrowing Sdt, b: borrowing Sdt) -> Bool {
        a.phys == b.phys && a.bytes.contentEquals(b.bytes)
    }
}

// MARK: - Tables

/// The root of the table tree: the XSDT found through the RSDP.
public struct Tables<M: PhysMem & ~Escapable>: ~Escapable {
    /// The memory accessor.
    public let mem: M
    /// The XSDT itself.
    public let xsdt: Sdt
    /// The RSDP's OEM ID.
    public let oemId: InlineArray<6, UInt8>

    /// Validates the RSDP at `rsdp` and the XSDT it points to.
    ///
    /// - Throws: Any `AcpiError` describing why the RSDP or XSDT was rejected.
    @_lifetime(copy mem)
    public init(mem: M, rsdp: UInt64) throws(AcpiError) {
        guard let v1 = mem.bytes(at: rsdp, length: rsdpV1Length), v1.count >= rsdpV1Length
        else { throw .unreachable(rsdp) }
        let rsd = AcpiError.badChecksum(.rsd)
        // "RSD PTR "
        let magic: InlineArray<8, UInt8> = [0x52, 0x53, 0x44, 0x20, 0x50, 0x54, 0x52, 0x20]
        var i = 0
        while i < 8 {
            if v1[i] != magic[i] { throw .badSignature }
            i += 1
        }
        if !checksumOk(v1) {
            throw rsd
        }
        if v1[15] < 2 {
            throw .acpi1
        }
        guard let v2 = mem.bytes(at: rsdp, length: rsdpV2Length), v2.count >= rsdpV2Length
        else { throw .unreachable(rsdp) }
        guard let len = u32At(v2, 20) else { throw .badLength(.rsd) }
        if Int(exactly: len) != rsdpV2Length {
            throw .badLength(.rsd)
        }
        if !checksumOk(v2) {
            throw rsd
        }
        guard let xsdtPa = u64At(v2, 24) else { throw .badLength(.rsd) }
        let xsdt = try Sdt.read(mem, at: xsdtPa)
        if xsdt.signature != .xsdt {
            throw .badSignature
        }
        if xsdt.body.count % 8 != 0 {
            throw .badLength(.xsdt)
        }
        var oemId = InlineArray<6, UInt8>(repeating: 0)
        i = 0
        while i < 6 {
            oemId[i] = v1[9 + i]
            i += 1
        }
        self.mem = mem
        self.xsdt = xsdt
        self.oemId = oemId
    }

    /// The physical addresses listed in the XSDT.
    @_lifetime(copy self)
    public func addresses() -> Addresses {
        Addresses(xsdt.body)
    }

    /// Every table, validated. A bad entry throws from `next()` and the walk can
    /// carry on.
    @_lifetime(copy self)
    public func iter() -> Walk {
        Walk(mem: mem, addresses: addresses())
    }

    /// The table at physical address `pa` (for tables the XSDT does not list,
    /// such as the DSDT).
    ///
    /// - Throws: As for `Sdt.read(_:at:)`.
    @_lifetime(copy self)
    public func read(_ pa: UInt64) throws(AcpiError) -> Sdt {
        try Sdt.read(mem, at: pa)
    }

    /// The first valid table with signature `sig`.
    @_lifetime(copy self)
    public func find(_ sig: Signature) -> Sdt? {
        var walk = iter()
        while true {
            do throws(AcpiError) {
                guard let t = try walk.next() else { return nil }
                if t.signature == sig { return t }
            } catch {
                continue
            }
        }
    }

    /// The addresses of an XSDT, eight little-endian bytes each.
    public struct Addresses: ~Escapable {
        private let body: Span<UInt8>
        private var index = 0

        @_lifetime(copy body)
        fileprivate init(_ body: Span<UInt8>) {
            self.body = body
        }

        /// The next address, or `nil` at the end. A trailing partial entry is
        /// ignored.
        public mutating func next() -> UInt64? {
            while index <= body.count - 8 {
                let at = index
                index += 8
                if let pa = u64At(body, at) { return pa }
            }
            return nil
        }
    }

    /// The walk `iter()` returns.
    public struct Walk: ~Escapable {
        private let mem: M
        private var addresses: Addresses

        @_lifetime(copy mem, copy addresses)
        fileprivate init(mem: M, addresses: Addresses) {
            self.mem = mem
            self.addresses = addresses
        }

        /// The next table, `nil` at the end.
        ///
        /// - Throws: As for `Sdt.read(_:at:)`, for that one entry.
        @_lifetime(copy self)
        public mutating func next() throws(AcpiError) -> Sdt? {
            guard let pa = addresses.next() else { return nil }
            return try Sdt.read(mem, at: pa)
        }
    }
}

// MARK: - Serial ports

/// A 16550 or PL011-family serial port described by SPCR or DBG2.
public struct SerialPort: Equatable, Sendable {
    /// The UART programming model.
    public var kind: UartKind
    /// Where its registers are.
    public var base: Gas

    public init(kind: UartKind, base: Gas) {
        self.kind = kind
        self.base = base
    }
}

/// UART programming models, from the DBG2 serial port subtypes.
public enum UartKind: Equatable, Sendable {
    /// A 16550-compatible UART (subtypes 0x0000, 0x0001, 0x0005, 0x0012).
    case ns16550
    /// An Arm PL011 (0x0003).
    case pl011
    /// An Arm SBSA generic UART (0x000D, 0x000E): the PL011 data and flag
    /// registers, 32-bit accesses only.
    case sbsaGeneric
    /// Anything else.
    case other(UInt16)

    /// Decodes a DBG2 serial subtype (SPCR uses the same numbers).
    public init(subtype v: UInt16) {
        switch v {
        case 0x0000, 0x0001, 0x0005, 0x0012: self = .ns16550
        case 0x0003: self = .pl011
        case 0x000d, 0x000e: self = .sbsaGeneric
        default: self = .other(v)
        }
    }
}

extension UartKind: Reportable {
    /// Rust's derived `Debug`: `Ns16550`, `Pl011`, `SbsaGeneric`, `Other(7)`.
    public func report(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .ns16550: out.write("Ns16550")
        case .pl011: out.write("Pl011")
        case .sbsaGeneric: out.write("SbsaGeneric")
        case .other(let v):
            out.write("Other(")
            out.write(v)
            out.write(")")
        }
    }
}
