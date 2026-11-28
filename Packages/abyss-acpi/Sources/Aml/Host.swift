// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/aml/src/host.rs (9a63d8e).
//
// The interface between the interpreter and the operating system: region
// space accesses, timing, notifications, and the global lock.
//
// The kernel implements `Host`; host tests implement it with memory-backed
// regions. Every hook except the plain region read and write has a default
// that is safe for an OS that does not support it yet (the access fails
// with `HostError.unsupported`, or the event is ignored).
//
// Behavior reference: `sys/dev/acpica/Osd/OsdHardware.c`,
// `OsdMemory.c`, `OsdSchedule.c`, `OsdSynch.c` (the OS services ACPICA asks
// FreeBSD for).
//
// Differences from Rust:
// - `Host` is a protocol used generically (`some Host`, `<H: Host>`): Embedded code has no
//   existentials. Its methods are `mutating`, as Rust's `&mut self`, and the defaults are
//   in a protocol extension.
// - `Result<T, HostError>` is `throws(HostError)`. `Vec<u8>` returned by `transfer` is a
//   `TryArray<UInt8>` (Rust moves it straight into `Value::Buffer`, now a `TryArray`: ADR-0009). `&Value` in `debug` is `borrowing Value`.
// - `BufferTransfer<'a>` and `GpioAccess<'a>` hold borrowed slices, so they are `~Escapable`
//   and hold `Span<UInt8>`s; `Option<&[u8]>` is `Span<UInt8>?`. Their derived `Debug` is
//   dropped (nothing formats them), as is that of `AccessWidth`, `PciAddress` and `RegionAccess`.
// - `RegionSpace`'s `Oem`/`Reserved` payload cases keep the derived order (variants in
//   declaration order, then the byte): `Comparable` is written out. `from_u8` and `to_u8`
//   are `init(byte:)` and `byte`.
// - `data_table`'s `Option<(u64, u64)>` is `(address: UInt64, length: UInt64)?`.
// - `mod attrib`'s constants are `Attrib`'s static lets.

import Alloc
import Fmt

/// Operation region address spaces (ACPI 6.5 §19.6.100, Table 19.36).
public enum RegionSpace: Sendable, Hashable, Comparable, BitwiseCopyable {
    /// System memory (0).
    case systemMemory
    /// System I/O ports (1).
    case systemIo
    /// PCI configuration space (2).
    case pciConfig
    /// Embedded controller (3).
    case embeddedControl
    /// SMBus (4), accessed with buffers.
    case smBus
    /// CMOS RAM (5).
    case systemCmos
    /// A PCI BAR (6).
    case pciBarTarget
    /// IPMI (7), accessed with buffers.
    case ipmi
    /// GPIO pins (8), through a `Connection`.
    case generalPurposeIo
    /// I2C, SPI, or UART devices (9), accessed with buffers through a
    /// `Connection`.
    case genericSerialBus
    /// Platform Communications Channel (0x0A); the region offset is the PCC
    /// subspace.
    case pcc
    /// Functional fixed hardware (0x7F).
    case functionalFixedHw
    /// OEM-defined (0x80–0xFF).
    case oem(UInt8)
    /// Reserved values.
    case reserved(UInt8)

    /// Decodes a `RegionSpace` byte.
    public init(byte v: UInt8) {
        switch v {
        case 0: self = .systemMemory
        case 1: self = .systemIo
        case 2: self = .pciConfig
        case 3: self = .embeddedControl
        case 4: self = .smBus
        case 5: self = .systemCmos
        case 6: self = .pciBarTarget
        case 7: self = .ipmi
        case 8: self = .generalPurposeIo
        case 9: self = .genericSerialBus
        case 0x0a: self = .pcc
        case 0x7f: self = .functionalFixedHw
        case 0x80...0xff: self = .oem(v)
        default: self = .reserved(v)
        }
    }

    /// The `RegionSpace` byte.
    public var byte: UInt8 {
        switch self {
        case .systemMemory: return 0
        case .systemIo: return 1
        case .pciConfig: return 2
        case .embeddedControl: return 3
        case .smBus: return 4
        case .systemCmos: return 5
        case .pciBarTarget: return 6
        case .ipmi: return 7
        case .generalPurposeIo: return 8
        case .genericSerialBus: return 9
        case .pcc: return 0x0a
        case .functionalFixedHw: return 0x7f
        case .oem(let v), .reserved(let v): return v
        }
    }

    /// True for the spaces whose fields transfer buffers through
    /// `Host.transfer` rather than integers.
    public var isBufferProtocol: Bool {
        switch self {
        case .smBus, .ipmi, .genericSerialBus: return true
        default: return false
        }
    }

    /// The case's position in declaration order, the first key of the derived `Ord`.
    private var rank: UInt8 {
        switch self {
        case .systemMemory: return 0
        case .systemIo: return 1
        case .pciConfig: return 2
        case .embeddedControl: return 3
        case .smBus: return 4
        case .systemCmos: return 5
        case .pciBarTarget: return 6
        case .ipmi: return 7
        case .generalPurposeIo: return 8
        case .genericSerialBus: return 9
        case .pcc: return 10
        case .functionalFixedHw: return 11
        case .oem: return 12
        case .reserved: return 13
        }
    }

    public static func < (a: RegionSpace, b: RegionSpace) -> Bool {
        if a.rank != b.rank { return a.rank < b.rank }
        switch (a, b) {
        case (.oem(let x), .oem(let y)), (.reserved(let x), .reserved(let y)): return x < y
        default: return false
        }
    }
}

/// The width of one region access.
public enum AccessWidth: Sendable, Hashable, Comparable, BitwiseCopyable {
    /// 8 bits.
    case u8
    /// 16 bits.
    case u16
    /// 32 bits.
    case u32
    /// 64 bits.
    case u64

    /// Bytes per access.
    public var bytes: UInt64 {
        switch self {
        case .u8: return 1
        case .u16: return 2
        case .u32: return 4
        case .u64: return 8
        }
    }

    /// Bits per access.
    public var bits: UInt64 { bytes * 8 }
}

/// A PCI function address, as derived for a `PCI_Config` region from
/// `_SEG`, `_BBN`, `_ADR`, and the bridges in between.
public struct PciAddress: Sendable, Hashable, Comparable, BitwiseCopyable {
    /// Segment group.
    public var segment: UInt16
    /// Bus.
    public var bus: UInt8
    /// Device.
    public var device: UInt8
    /// Function.
    public var function: UInt8

    public init(segment: UInt16, bus: UInt8, device: UInt8, function: UInt8) {
        self.segment = segment
        self.bus = bus
        self.device = device
        self.function = function
    }

    /// Lexicographic by field, in declaration order, as the derived `Ord`.
    public static func < (a: PciAddress, b: PciAddress) -> Bool {
        if a.segment != b.segment { return a.segment < b.segment }
        if a.bus != b.bus { return a.bus < b.bus }
        if a.device != b.device { return a.device < b.device }
        return a.function < b.function
    }
}

/// One integer access to an operation region.
public struct RegionAccess: Sendable, Equatable, BitwiseCopyable {
    /// The region's space.
    public var space: RegionSpace
    /// The region node, so a host can tell embedded controllers or PCC
    /// channels apart.
    public var region: NodeId
    /// The region's offset operand: an address for memory and I/O, a
    /// configuration offset for PCI, the subspace for PCC.
    public var base: UInt64
    /// Byte offset of this access within the region.
    public var offset: UInt64
    /// Access width.
    public var width: AccessWidth
    /// For `PCI_Config` and `PciBarTarget`, the function.
    public var pci: PciAddress?

    public init(space: RegionSpace, region: NodeId, base: UInt64, offset: UInt64,
                width: AccessWidth, pci: PciAddress?) {
        self.space = space
        self.region = region
        self.base = base
        self.offset = offset
        self.width = width
        self.pci = pci
    }

    /// `base + offset`, the address for memory, I/O, and PCI configuration
    /// accesses (wrapping, as the hardware address does).
    public var address: UInt64 { base &+ offset }
}

/// The access attributes of SMBus and `GenericSerialBus` fields
/// (`AccessAs`'s `AccessAttribute`, ACPI 6.5 §19.6.7): which protocol a
/// field's transfer uses.
public enum Attrib {
    /// `AttribQuick`: the address alone, the read/write bit as data.
    public static let quick: UInt8 = 0x02
    /// `AttribSendReceive`: one byte, no command.
    public static let sendReceive: UInt8 = 0x04
    /// `AttribByte`: a command, then one byte.
    public static let byte: UInt8 = 0x06
    /// `AttribWord`: a command, then two bytes.
    public static let word: UInt8 = 0x08
    /// `AttribBlock`: a command, then a count and that many bytes.
    public static let block: UInt8 = 0x0a
    /// `AttribBytes(n)`: a command, then `n` bytes.
    public static let bytes: UInt8 = 0x0b
    /// `AttribProcessCall`: a command and a word written, a word read
    /// back.
    public static let processCall: UInt8 = 0x0c
    /// `AttribBlockProcessCall`: a command and a block written, a block
    /// read back.
    public static let blockProcessCall: UInt8 = 0x0d
    /// `AttribRawBytes(n)`: `n` bytes, no command.
    public static let rawBytes: UInt8 = 0x0e
    /// `AttribRawProcessBytes(n)`: `n` bytes written, then read back, no
    /// command.
    public static let rawProcessBytes: UInt8 = 0x0f
}

/// A buffer-protocol field access (SMBus, IPMI, `GenericSerialBus`).
public struct BufferTransfer: ~Escapable {
    /// The region's space.
    public var space: RegionSpace
    /// The region node.
    public var region: NodeId
    /// The field's byte offset in the region: the SMBus or serial-bus
    /// command, or the IPMI network function and command.
    public var command: UInt64
    /// The access attribute byte (`AttribByte`, `AttribBlock`, …).
    public var attrib: UInt8
    /// The access length for the attributes that take one.
    public var accessLen: UInt8
    /// The `Connection` resource descriptor, for `GenericSerialBus`.
    public var connection: Span<UInt8>?
    /// The data written, or `nil` for a read.
    public var write: Span<UInt8>?
    /// The node whose handler serves the region: the nearest at or above
    /// it with one installed for its space (`Interpreter.installHandler`),
    /// as ACPICA finds a region's handler. `nil` if no handler is.
    public var handler: NodeId?

    @_lifetime(copy connection, copy write)
    public init(space: RegionSpace, region: NodeId, command: UInt64, attrib: UInt8, accessLen: UInt8,
                connection: Span<UInt8>?, write: Span<UInt8>?, handler: NodeId?) {
        self.space = space
        self.region = region
        self.command = command
        self.attrib = attrib
        self.accessLen = accessLen
        self.connection = connection
        self.write = write
        self.handler = handler
    }
}

/// A GPIO field access.
public struct GpioAccess: ~Escapable {
    /// The region node.
    public var region: NodeId
    /// The `Connection` resource descriptor (a `GpioIo`).
    public var connection: Span<UInt8>
    /// Index of the first pin in the connection's pin table.
    public var pin: UInt64
    /// Number of pins.
    public var count: UInt64
    /// The node whose handler serves the region, as for
    /// `BufferTransfer.handler`.
    public var handler: NodeId?

    @_lifetime(copy connection)
    public init(region: NodeId, connection: Span<UInt8>, pin: UInt64, count: UInt64, handler: NodeId?) {
        self.region = region
        self.connection = connection
        self.pin = pin
        self.count = count
        self.handler = handler
    }
}

/// Why a host operation failed.
public enum HostError: Error, Sendable, Equatable, BitwiseCopyable {
    /// The host does not implement this space or operation.
    case unsupported
    /// The host refused the access (for example a protected range).
    case denied
    /// The access was attempted and failed.
    case failed
}

extension HostError: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .unsupported: out.write("Unsupported")
        case .denied: out.write("Denied")
        case .failed: out.write("Failed")
        }
    }
}

/// Operating system services the interpreter needs.
public protocol Host: ~Copyable {
    /// Reads from an operation region.
    ///
    /// - Throws: Whatever `HostError` describes the failure; the AML operation that
    ///   made the access then fails.
    mutating func read(_ access: RegionAccess) throws(HostError) -> UInt64

    /// Writes to an operation region.
    ///
    /// - Throws: Whatever `HostError` describes the failure.
    mutating func write(_ access: RegionAccess, _ value: UInt64) throws(HostError)

    /// Performs a buffer-protocol transfer and returns the result buffer
    /// (status, length, data for SMBus).
    ///
    /// - Throws: `HostError.unsupported` by default.
    mutating func transfer(_ req: borrowing BufferTransfer) throws(HostError) -> TryArray<UInt8>

    /// Reads GPIO pins.
    ///
    /// - Throws: `HostError.unsupported` by default.
    mutating func gpioRead(_ access: borrowing GpioAccess) throws(HostError) -> UInt64

    /// Writes GPIO pins.
    ///
    /// - Throws: `HostError.unsupported` by default.
    mutating func gpioWrite(_ access: borrowing GpioAccess, _ value: UInt64) throws(HostError)

    /// `Sleep`: yields for at least `ms` milliseconds.
    mutating func sleep(_ ms: UInt64)

    /// `Stall`: busy-waits for `us` microseconds.
    mutating func stall(_ us: UInt64)

    /// `Timer`: a monotonic count in 100 ns units. The default of 0
    /// disables the loop timeout.
    mutating func timer() -> UInt64

    /// `Notify(node, value)`.
    mutating func notify(_ node: NodeId, _ value: UInt64)

    /// Acquires the ACPI global lock, waiting up to `timeoutMs`
    /// (0xFFFF waits forever). Returns false on timeout.
    mutating func acquireGlobalLock(timeoutMs: UInt16) -> Bool

    /// Releases the ACPI global lock.
    mutating func releaseGlobalLock()

    /// `Fatal(type, code, arg)`: firmware reports a fatal condition.
    mutating func fatal(kind: UInt8, code: UInt32, arg: UInt64)

    /// A value stored to the Debug object.
    mutating func debug(_ value: borrowing Value)

    /// Finds an ACPI table for `DataTableRegion`: its physical address and
    /// length.
    mutating func dataTable(signature: Span<UInt8>, oemId: Span<UInt8>,
                            oemTableId: Span<UInt8>) -> (address: UInt64, length: UInt64)?
}

extension Host where Self: ~Copyable {
    public mutating func transfer(_ req: borrowing BufferTransfer) throws(HostError) -> TryArray<UInt8> {
        throw .unsupported
    }

    public mutating func gpioRead(_ access: borrowing GpioAccess) throws(HostError) -> UInt64 {
        throw .unsupported
    }

    public mutating func gpioWrite(_ access: borrowing GpioAccess, _ value: UInt64) throws(HostError) {
        throw .unsupported
    }

    public mutating func sleep(_ ms: UInt64) {}

    public mutating func stall(_ us: UInt64) {}

    public mutating func timer() -> UInt64 { 0 }

    public mutating func notify(_ node: NodeId, _ value: UInt64) {}

    public mutating func acquireGlobalLock(timeoutMs: UInt16) -> Bool { true }

    public mutating func releaseGlobalLock() {}

    public mutating func fatal(kind: UInt8, code: UInt32, arg: UInt64) {}

    public mutating func debug(_ value: borrowing Value) {}

    public mutating func dataTable(signature: Span<UInt8>, oemId: Span<UInt8>,
                                   oemTableId: Span<UInt8>) -> (address: UInt64, length: UInt64)? {
        nil
    }
}

// Rust's derived `Debug`: the case names, `Oem(128)`, `Reserved(11)`.
extension RegionSpace: Reportable {
    public func report(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .systemMemory: out.write("SystemMemory")
        case .systemIo: out.write("SystemIo")
        case .pciConfig: out.write("PciConfig")
        case .embeddedControl: out.write("EmbeddedControl")
        case .smBus: out.write("SmBus")
        case .systemCmos: out.write("SystemCmos")
        case .pciBarTarget: out.write("PciBarTarget")
        case .ipmi: out.write("Ipmi")
        case .generalPurposeIo: out.write("GeneralPurposeIo")
        case .genericSerialBus: out.write("GenericSerialBus")
        case .pcc: out.write("Pcc")
        case .functionalFixedHw: out.write("FunctionalFixedHw")
        case .oem(let v):
            out.write("Oem(")
            out.write(v)
            out.write(")")
        case .reserved(let v):
            out.write("Reserved(")
            out.write(v)
            out.write(")")
        }
    }
}
