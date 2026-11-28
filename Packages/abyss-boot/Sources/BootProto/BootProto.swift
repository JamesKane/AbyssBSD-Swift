// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust boot/bootproto/src/lib.rs (9a63d8e).
//
// The loader -> kernel handoff contract, version 1.
//
// The loader builds a `BootInfo` in memory it allocates as `MemoryKind.bootData`, builds the
// initial page tables described in `Layout.swift`, exits boot services, and calls the kernel's
// entry point at its **physical** address with the firmware's identity mapping still live:
//
//     entry(boot_info: PhysAddr, kernel_root: PhysAddr, identity_root: PhysAddr) -> !
//
// using the System V calling convention on x86_64 (`rdi`, `rsi`, `rdx`) and AAPCS64 on aarch64
// (`x0`, `x1`, `x2`). `kernel_root` maps the upper half (DMAP, device window, kernel image);
// `identity_root` maps every RAM range 1:1 in the lower half so the entry code can switch tables
// while executing from physical addresses. On x86_64 both are the same PML4. On aarch64 they go
// into TTBR1_EL1 and TTBR0_EL1, and the entry code also leaves EL2 if firmware ran there. Leaf
// entries use the memory-attribute encodings in `pt::x86_64::PAT` and `pt::aarch64::MAIR`, which
// the entry code programs before switching tables.
//
// The kernel validates `Header` before reading anything else, and rejects a handoff whose
// version or size it does not know. Every field is plain data, and every pointer is a physical
// address the kernel reaches through the DMAP.
//
// Differences from Rust:
// - Rust's `#[repr(C)]` / `#[repr(u32)]` / `#[repr(C, u32)]` layouts have no Swift form: these
//   are ordinary Swift structs and enums, so their layout is Swift's. Loader and kernel are both
//   Swift, so they agree. `Header.current.size` is `MemoryLayout<BootInfo>.size`, not Rust's
//   `size_of::<BootInfo>()`. The C-header exemplar (ADR-0003) is where a C-visible layout would
//   be fixed later.
// - `const _: () = assert!(size_of::<BootInfo>() < 1 << 16)` is a test.
// - `MAGIC` and `VERSION` are `handoffMagic` and `handoffVersion`, so they do not collide with
//   `Header`'s fields of the same name.
// - `Header.validate()` is `throws(HandoffError)` (Rust: `Result`); `HandoffError` is an `Error`.
// - `MemoryKind`'s and `EntropySource`'s `repr(u32)` become `UInt32` raw values.
// - `Opt.get()` stays `get()`; `From<Option<T>>` is `init(_:)`. `Table::EMPTY` is `Table.empty`.
//   `Table::new` is `init(base:len:)`; `Table` has no `PhantomData` (Swift allows an unused
//   generic parameter).
// - `[u8; N]` is `InlineArray<N, UInt8>`; `Entropy`'s derived `PartialEq` is written by hand.
// - `MemoryRegion.range` computes `start + pages * PAGE_SIZE` with wrapping arithmetic, as
//   Rust's release build does (Rust's debug build panics): `pages` comes from the loader.
// - `Debug` derives are not carried over except `HandoffError`'s, which is a `DebugReportable`
//   because the kernel reports a rejected handoff. Nothing else in the crate is formatted.

@_exported import Addr
import Fmt

/// `"ABYSSBI\0"`, little-endian.
public let handoffMagic: UInt64 = 0x0049_4253_5359_4241
/// The handoff version this crate describes.
public let handoffVersion: UInt32 = 4

/// A C-layout optional value.
///
/// `Option<T>` has no defined layout for most `T`, so the handoff uses this
/// instead and converts at the edges.
public enum Opt<T> {
    /// No value.
    case none
    /// A value.
    case some(T)

    /// Converts from an optional.
    @inlinable
    public init(_ o: T?) {
        switch o {
        case nil: self = .none
        case .some(let v): self = .some(v)
        }
    }

    /// Converts to an optional.
    @inlinable
    public func get() -> T? {
        switch self {
        case .none: return nil
        case .some(let v): return v
        }
    }
}

extension Opt: Equatable where T: Equatable {}
extension Opt: Sendable where T: Sendable {}

/// A physically contiguous array of `T` in boot data.
public struct Table<T>: Sendable {
    /// Physical address of the first element.
    public var base: PhysAddr
    /// Number of elements.
    public var len: UInt64

    /// Describes `len` elements at `base`.
    @inlinable
    public init(base: PhysAddr, len: UInt64) {
        self.base = base
        self.len = len
    }

    /// The empty table.
    @inlinable
    public static var empty: Self { Self(base: .zero, len: 0) }
}

/// Identifies a handoff structure. Always first.
public struct Header: Sendable, Equatable {
    /// `handoffMagic`.
    public var magic: UInt64
    /// `handoffVersion`.
    public var version: UInt32
    /// `MemoryLayout<BootInfo>.size` as built by the loader.
    public var size: UInt32

    @inlinable
    public init(magic: UInt64, version: UInt32, size: UInt32) {
        self.magic = magic
        self.version = version
        self.size = size
    }

    /// The header this crate's loader writes.
    public static var current: Header {
        // The size is checked to fit 16 bits by the `constantsAndInvariants` test.
        Header(
            magic: handoffMagic, version: handoffVersion,
            size: UInt32(truncatingIfNeeded: MemoryLayout<BootInfo>.size))
    }

    /// Checks that a handoff with this header can be read as `BootInfo`.
    public func validate() throws(HandoffError) {
        if magic != handoffMagic {
            throw .badMagic(magic)
        }
        if version != handoffVersion {
            throw .unsupportedVersion(version)
        }
        let expected = Header.current.size
        if size != expected {
            throw .sizeMismatch(expected: expected, found: size)
        }
    }
}

/// Why a handoff was rejected.
public enum HandoffError: Error, Sendable, Equatable {
    /// Not a handoff at all.
    case badMagic(UInt64)
    /// A version this kernel does not understand.
    case unsupportedVersion(UInt32)
    /// Same version, different layout: loader and kernel are out of step.
    /// `expected` is what this kernel expects, `found` what the loader wrote.
    case sizeMismatch(expected: UInt32, found: UInt32)
}

extension HandoffError: DebugReportable {
    public func debugReport(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .badMagic(let m):
            out.write("BadMagic(")
            out.write(m, .decimal)
            out.write(")")
        case .unsupportedVersion(let v):
            out.write("UnsupportedVersion(")
            out.write(v, .decimal)
            out.write(")")
        case .sizeMismatch(let expected, let found):
            out.write("SizeMismatch { expected: ")
            out.write(expected, .decimal)
            out.write(", found: ")
            out.write(found, .decimal)
            out.write(" }")
        }
    }
}

/// Everything the loader hands the kernel.
public struct BootInfo: Sendable {
    /// Must be `Header.current`.
    public var header: Header
    /// Where the kernel image was placed.
    public var kernel: KernelImage
    /// The physical memory map after `ExitBootServices`, sorted by address,
    /// with no overlaps and adjacent regions of the same kind merged.
    public var memoryMap: Table<MemoryRegion>
    /// The early serial console, if the loader found one.
    public var serial: Opt<Serial>
    /// The GOP framebuffer, if there is one.
    public var framebuffer: Opt<Framebuffer>
    /// Firmware tables and services.
    public var firmware: Firmware
    /// The kernel command line, UTF-8, not NUL-terminated.
    public var cmdline: Table<UInt8>
    /// Variables the loader sets in the kernel environment (FreeBSD's
    /// static environment: `hint.smbios.0.mem`, `smbios.*`), each
    /// `name=value` and NUL-terminated, sorted by name. The command line's
    /// `name=value` words are set after them.
    public var env: Table<UInt8>
    /// The kernel's ELF symbol table, for symbolized backtraces.
    public var symbols: Opt<Symbols>
    /// Random bytes from the firmware RNG, or zero if it had none.
    public var entropy: Entropy
    /// The persistent log ring, formatted and empty.
    public var log: Opt<LogRing>
    /// The memory disk (`EFI/ABYSS/MD` on the ESP, a ustar archive), in
    /// `MemoryKind.bootData`, if there was one.
    public var md: Opt<PhysRange>
    /// The unique GUID of the GPT partition the loader was loaded from (its
    /// ESP), in on-disk byte order, as the partition's device path gives
    /// it. The kernel mounts that ESP, and no other, on `/boot/efi`.
    public var bootPartition: Opt<InlineArray<16, UInt8>>

    @inlinable
    public init(
        header: Header, kernel: KernelImage, memoryMap: Table<MemoryRegion>,
        serial: Opt<Serial>, framebuffer: Opt<Framebuffer>, firmware: Firmware,
        cmdline: Table<UInt8>, env: Table<UInt8>, symbols: Opt<Symbols>, entropy: Entropy,
        log: Opt<LogRing>, md: Opt<PhysRange>, bootPartition: Opt<InlineArray<16, UInt8>>
    ) {
        self.header = header
        self.kernel = kernel
        self.memoryMap = memoryMap
        self.serial = serial
        self.framebuffer = framebuffer
        self.firmware = firmware
        self.cmdline = cmdline
        self.env = env
        self.symbols = symbols
        self.entropy = entropy
        self.log = log
        self.md = md
        self.bootPartition = bootPartition
    }
}

/// The persistent log ring (format: `lib/logring`), in memory of kind
/// `MemoryKind.logRing`.
public struct LogRing: Sendable, Equatable {
    /// Where it is.
    public var region: PhysRange
    /// Bytes of the previous boot's log the loader saved to the ESP
    /// (`EFI/ABYSS/PREVLOG.TXT`); zero if there was none.
    public var recovered: UInt64
    /// Boots since the ring was first created.
    public var boots: UInt64

    @inlinable
    public init(region: PhysRange, recovered: UInt64, boots: UInt64) {
        self.region = region
        self.recovered = recovered
        self.boots = boots
    }
}

/// Placement of the kernel image.
public struct KernelImage: Sendable, Equatable {
    /// Physical address of the first byte of the image (2 MiB aligned).
    public var phys: PhysAddr
    /// Virtual address the first byte is mapped at: the link address plus
    /// `slide`.
    public var virt: VirtAddr
    /// Size of the mapped image in bytes (a multiple of the page size).
    public var size: UInt64
    /// The KASLR slide applied to the link address.
    public var slide: UInt64

    @inlinable
    public init(phys: PhysAddr, virt: VirtAddr, size: UInt64, slide: UInt64) {
        self.phys = phys
        self.virt = virt
        self.size = size
        self.slide = slide
    }
}

/// One physical memory map entry. Lengths are in base pages.
public struct MemoryRegion: Sendable, Equatable {
    /// First byte.
    public var start: PhysAddr
    /// Length in `pageSize` pages.
    public var pages: UInt64
    /// What the region holds.
    public var kind: MemoryKind
    /// Must be zero.
    public var reserved: UInt32
    /// The firmware's attribute bits for the region (UEFI `EFI_MEMORY_*`).
    public var firmwareAttributes: UInt64

    @inlinable
    public init(
        start: PhysAddr, pages: UInt64, kind: MemoryKind, reserved: UInt32,
        firmwareAttributes: UInt64
    ) {
        self.start = start
        self.pages = pages
        self.kind = kind
        self.reserved = reserved
        self.firmwareAttributes = firmwareAttributes
    }

    /// The region as a physical range.
    @inlinable
    public var range: PhysRange {
        PhysRange(start: start, end: PhysAddr(start.value &+ pages &* pageSize))
    }
}

/// What a memory region holds.
public enum MemoryKind: UInt32, Sendable, Equatable {
    /// Usable RAM, including everything firmware boot services used.
    case free = 1
    /// The kernel image.
    case kernel = 2
    /// Loader data the kernel reads at boot: this structure, the memory
    /// map, the initial page tables, symbols. Reclaimable once consumed.
    case bootData = 3
    /// The persistent log ring, which survives a warm reset.
    case logRing = 4
    /// ACPI tables; reclaimable once parsed.
    case acpiReclaimable = 5
    /// ACPI non-volatile storage; never touch.
    case acpiNvs = 6
    /// UEFI runtime services code.
    case runtimeCode = 7
    /// UEFI runtime services data.
    case runtimeData = 8
    /// Memory-mapped I/O the firmware described.
    case mmio = 9
    /// Reserved by firmware or a device.
    case reserved = 10
    /// RAM with errors.
    case unusable = 11
    /// Byte-addressable persistent memory.
    case persistent = 12

    /// Whether the region is RAM (and so belongs in the DMAP).
    @inlinable
    public var isRam: Bool {
        switch self {
        case .free, .kernel, .bootData, .logRing, .acpiReclaimable, .acpiNvs, .runtimeCode,
            .runtimeData:
            return true
        default:
            return false
        }
    }
}

/// The early serial console. The loader leaves the UART configured as
/// firmware set it up (baud rate, framing); the kernel only reads and writes
/// data.
public enum Serial: Sendable, Equatable {
    /// A 16550-compatible UART in x86 I/O port space, at base I/O port `port`.
    case ns16550Port(port: UInt16)
    /// A 16550-compatible UART in MMIO space.
    case ns16550Mmio(Mmio)
    /// An Arm PL011 or SBSA generic UART.
    case pl011(Mmio)
}

/// A device register block the loader mapped into the device window.
public struct Mmio: Sendable, Equatable {
    /// Physical base.
    public var phys: PhysAddr
    /// Where the loader mapped it (Device memory, non-executable).
    public var virt: VirtAddr
    /// Bytes mapped.
    public var size: UInt64
    /// Register stride as a shift: register `n` is at `n << regShift`.
    public var regShift: UInt8
    /// Access width in bytes (1, 2, or 4).
    public var accessWidth: UInt8

    @inlinable
    public init(
        phys: PhysAddr, virt: VirtAddr, size: UInt64, regShift: UInt8, accessWidth: UInt8
    ) {
        self.phys = phys
        self.virt = virt
        self.size = size
        self.regShift = regShift
        self.accessWidth = accessWidth
    }
}

/// A linear framebuffer, mapped write-combining in the device window.
public struct Framebuffer: Sendable, Equatable {
    /// Physical base.
    public var phys: PhysAddr
    /// Where the loader mapped it.
    public var virt: VirtAddr
    /// Bytes mapped.
    public var size: UInt64
    /// Visible width in pixels.
    public var width: UInt32
    /// Visible height in pixels.
    public var height: UInt32
    /// Pixels per scan line (>= `width`).
    public var stride: UInt32
    /// How a 32-bit pixel is laid out.
    public var format: PixelFormat

    @inlinable
    public init(
        phys: PhysAddr, virt: VirtAddr, size: UInt64, width: UInt32, height: UInt32,
        stride: UInt32, format: PixelFormat
    ) {
        self.phys = phys
        self.virt = virt
        self.size = size
        self.width = width
        self.height = height
        self.stride = stride
        self.format = format
    }
}

/// Layout of a 32-bit framebuffer pixel.
public enum PixelFormat: Sendable, Equatable {
    /// Byte 0 red, 1 green, 2 blue, 3 reserved.
    case rgbx
    /// Byte 0 blue, 1 green, 2 red, 3 reserved.
    case bgrx
    /// Arbitrary channel masks: the bits of each channel.
    case masks(red: UInt32, green: UInt32, blue: UInt32)
}

/// Firmware tables and services, all physical addresses.
public struct Firmware: Sendable, Equatable {
    /// ACPI 2.0+ RSDP.
    public var rsdp: Opt<PhysAddr>
    /// SMBIOS 3.0 entry point.
    public var smbios3: Opt<PhysAddr>
    /// The UEFI system table.
    public var uefiSystemTable: PhysAddr
    /// The UEFI runtime services table. Callable through a 1:1 mapping of
    /// the runtime regions: the loader does not call `SetVirtualAddressMap`.
    public var uefiRuntimeServices: PhysAddr
    /// UEFI revision (`major << 16 | minor`).
    public var uefiRevision: UInt32
    /// Must be zero.
    public var reserved: UInt32

    @inlinable
    public init(
        rsdp: Opt<PhysAddr>, smbios3: Opt<PhysAddr>, uefiSystemTable: PhysAddr,
        uefiRuntimeServices: PhysAddr, uefiRevision: UInt32, reserved: UInt32
    ) {
        self.rsdp = rsdp
        self.smbios3 = smbios3
        self.uefiSystemTable = uefiSystemTable
        self.uefiRuntimeServices = uefiRuntimeServices
        self.uefiRevision = uefiRevision
        self.reserved = reserved
    }
}

/// Where the kernel's ELF symbols are.
public struct Symbols: Sendable, Equatable {
    /// `.symtab` contents (an array of `Elf64_Sym`).
    public var symtab: PhysRange
    /// `.strtab` contents.
    public var strtab: PhysRange

    @inlinable
    public init(symtab: PhysRange, strtab: PhysRange) {
        self.symtab = symtab
        self.strtab = strtab
    }
}

/// Seed material for the kernel's RNG.
public struct Entropy: Sendable {
    /// Random bytes.
    public var bytes: InlineArray<32, UInt8>
    /// Where they came from.
    public var source: EntropySource

    @inlinable
    public init(bytes: InlineArray<32, UInt8>, source: EntropySource) {
        self.bytes = bytes
        self.source = source
    }
}

extension Entropy: Equatable {
    @inlinable
    public static func == (a: Entropy, b: Entropy) -> Bool {
        if a.source != b.source { return false }
        var i = 0
        while i < 32 {
            if a.bytes[i] != b.bytes[i] { return false }
            i += 1
        }
        return true
    }
}

/// Where `Entropy` came from.
public enum EntropySource: UInt32, Sendable, Equatable {
    /// No source; the bytes are zero.
    case none = 0
    /// `EFI_RNG_PROTOCOL`.
    case uefiRng = 1
    /// A CPU instruction (`RDRAND`, `RNDR`).
    case cpu = 2
    /// Timer jitter only. Not cryptographically useful.
    case timer = 3
}
