// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/acpi-tables/src/gtdt.rs (9a63d8e).
//
// Generic Timer Description Table (ACPI 6.5 §5.2.25): the Arm generic timer
// interrupts, memory-mapped timer blocks, and SBSA watchdogs.
//
// Behavior reference: `sys/arm/arm/generic_timer.c`.
//
// Differences from Rust: `parse` is `Gtdt(parsing:)`; the `Option`-returning accessors
// are computed properties; `platform_timers()` returns `PlatformTimers` and
// `GtBlock::frames()` returns `GtFrames`, whose `next()` follows Lib.swift. `GtFrames`
// skips a frame that fails to decode, as `filter_map` does (none can: each is 40
// bytes). Counts and offsets from u32 fields are `Int`, and `count * 40` is checked.

private let cntControlBaseOffset = headerLength
private let secureEl1Offset = 48
private let nonsecureEl1Offset = 56
private let virtualEl1Offset = 64
private let nonsecureEl2Offset = 72
private let cntReadBaseOffset = 80
private let platformCount = 88
private let platformOffset = 92
private let virtualEl2Offset = 96
/// The ACPI 5.0 table: through the non-secure EL2 timer.
private let minLength = 80

private let gtFrameLength = 40

private let short = AcpiError.malformed(.gtdtPlatformTimerTooShort)
private let walkError = AcpiError.malformed(.gtdtPlatformTimerLength)

/// A parsed GTDT.
public struct Gtdt: ~Escapable {
    private let bytes: Span<UInt8>
    private let revision: UInt8

    /// Parses a GTDT. The ACPI 5.0 layout (80 bytes) is the minimum.
    ///
    /// - Throws: `.badSignature` for another table, `.badLength` if it is
    ///   shorter than the ACPI 5.0 layout.
    @_lifetime(copy t)
    public init(parsing t: Sdt) throws(AcpiError) {
        if t.signature != .gtdt {
            throw .badSignature
        }
        if t.bytes.count < minLength {
            throw .badLength(.gtdt)
        }
        bytes = t.bytes
        revision = t.revision
    }
}

/// Generic timer interrupt flags (ACPI 6.5 Table 5.125).
public struct TimerFlags: Equatable, Sendable {
    public var rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// The interrupt is edge triggered (else level).
    public var edgeTriggered: Bool { rawValue & 1 != 0 }

    /// The interrupt is active low (else active high).
    public var activeLow: Bool { rawValue & 2 != 0 }

    /// The timer keeps counting in all power states. Only defined for the
    /// per-processor timers.
    public var alwaysOn: Bool { rawValue & 4 != 0 }
}

/// A timer interrupt.
public struct TimerInterrupt: Equatable, Sendable {
    /// The GSIV (a PPI for per-processor timers).
    public var gsiv: UInt32
    /// Trigger mode, polarity, and always-on.
    public var flags: TimerFlags

    public init(gsiv: UInt32, flags: TimerFlags) {
        self.gsiv = gsiv
        self.flags = flags
    }
}

extension Gtdt {
    private var fields: Fields {
        @_lifetime(copy self)
        get { Fields(bytes, .badLength(.gtdt)) }
    }

    /// An address field where all-ones (and 0) mean "not provided".
    private func address(_ off: Int) -> UInt64? {
        guard let a = try? fields.u64(off), a != 0, a != UInt64.max else { return nil }
        return a
    }

    /// A GSIV and flags pair, `nil` if the GSIV is 0 (not provided) or the
    /// table is too short.
    private func timer(_ off: Int) -> TimerInterrupt? {
        let f = fields
        guard let gsiv = try? f.u32(off), gsiv != 0 else { return nil }
        guard let flags = try? f.u32(off + 4) else { return nil }
        return TimerInterrupt(gsiv: gsiv, flags: TimerFlags(rawValue: flags))
    }

    /// The physical address of the `CNTControlBase` frame, if provided.
    public var cntControlBase: UInt64? {
        address(cntControlBaseOffset)
    }

    /// The physical address of the `CNTReadBase` frame, if provided.
    public var cntReadBase: UInt64? {
        address(cntReadBaseOffset)
    }

    /// The secure EL1 physical timer.
    public var secureEl1: TimerInterrupt? {
        timer(secureEl1Offset)
    }

    /// The non-secure EL1 physical timer.
    public var nonsecureEl1: TimerInterrupt? {
        timer(nonsecureEl1Offset)
    }

    /// The EL1 virtual timer.
    public var virtualEl1: TimerInterrupt? {
        timer(virtualEl1Offset)
    }

    /// The non-secure EL2 physical timer.
    public var nonsecureEl2: TimerInterrupt? {
        timer(nonsecureEl2Offset)
    }

    /// The EL2 virtual timer (revision 3, ACPI 6.3). Earlier revisions may
    /// place platform timers where this field would be, so it is read only
    /// from revision 3 tables whose platform timers do not overlap it.
    public var virtualEl2: TimerInterrupt? {
        let f = fields
        let overlaps: Bool
        if let count = try? f.u32(platformCount) {
            if count == 0 {
                overlaps = false
            } else if let off = try? f.u32(platformOffset) {
                // `usize::try_from(off).map_or(true, ...)`: always fits on 64-bit.
                overlaps = Int(exactly: off).map { $0 < virtualEl2Offset + 8 } ?? true
            } else {
                overlaps = true
            }
        } else {
            overlaps = true
        }
        if revision < 3 || overlaps {
            return nil
        }
        return timer(virtualEl2Offset)
    }

    /// The memory-mapped platform timers. Absent in ACPI 5.0 tables. A
    /// malformed structure throws one error and ends the walk.
    @_lifetime(copy self)
    public func platformTimers() -> PlatformTimers {
        let f = fields
        let walk: Entries
        if let count = try? f.u32(platformCount), count != 0 {
            do throws(AcpiError) {
                let off32 = try f.u32(platformOffset)
                if let off = Int(exactly: off32), off >= platformOffset + 4 {
                    walk = Entries(bytes, off: off, left: count, lenField: .u16, err: walkError)
                } else {
                    walk = .failed(walkError)
                }
            } catch {
                walk = .failed(error)
            }
        } else {
            walk = .empty(err: walkError)
        }
        return PlatformTimers(walk)
    }
}

/// Iterator returned by `Gtdt.platformTimers()`.
public struct PlatformTimers: ~Escapable {
    private var entries: Entries

    @_lifetime(copy entries)
    fileprivate init(_ entries: consuming Entries) {
        self.entries = entries
    }

    /// The next platform timer, `nil` at the end.
    @_lifetime(copy self)
    public mutating func next() throws(AcpiError) -> PlatformTimer? {
        guard let raw = try entries.next() else { return nil }
        return try decode(raw)
    }
}

/// A platform timer structure.
public enum PlatformTimer: ~Escapable {
    /// A memory-mapped generic timer block (type 0).
    case gtBlock(GtBlock)
    /// An SBSA generic watchdog (type 1).
    case watchdog(Watchdog)
    /// A structure this parser does not decode: its type, and the whole
    /// structure, header included.
    case other(kind: UInt8, bytes: Span<UInt8>)
}

/// A GT block: a `CNTCTLBase` frame and up to eight timer frames.
public struct GtBlock: ~Escapable {
    /// Physical address of the `CNTCTLBase` frame.
    public let cntCtlBase: UInt64
    private let frameBytes: Span<UInt8>

    @_lifetime(copy frameBytes)
    fileprivate init(cntCtlBase: UInt64, frameBytes: Span<UInt8>) {
        self.cntCtlBase = cntCtlBase
        self.frameBytes = frameBytes
    }

    /// The timer frames, validated to lie inside the block structure.
    @_lifetime(copy self)
    public func frames() -> GtFrames {
        GtFrames(frameBytes)
    }
}

/// The frames of a `GtBlock`.
public struct GtFrames: ~Escapable {
    private let bytes: Span<UInt8>
    private var index = 0

    @_lifetime(copy bytes)
    fileprivate init(_ bytes: Span<UInt8>) {
        self.bytes = bytes
    }

    /// The next frame, `nil` at the end.
    public mutating func next() -> GtFrame? {
        while index <= bytes.count - gtFrameLength {
            let at = index
            index += gtFrameLength
            if let chunk = bytes.get(at, at + gtFrameLength), let f = frame(chunk) {
                return f
            }
        }
        return nil
    }
}

extension GtBlock: Equatable {
    public static func == (a: borrowing GtBlock, b: borrowing GtBlock) -> Bool {
        a.cntCtlBase == b.cntCtlBase && a.frameBytes.contentEquals(b.frameBytes)
    }
}

extension PlatformTimer: Equatable {
    public static func == (a: borrowing PlatformTimer, b: borrowing PlatformTimer) -> Bool {
        switch (copy a, copy b) {
        case (.gtBlock(let x), .gtBlock(let y)): return x == y
        case (.watchdog(let x), .watchdog(let y)): return x == y
        case (.other(let k1, let b1), .other(let k2, let b2)):
            return k1 == k2 && b1.contentEquals(b2)
        default: return false
        }
    }
}

/// Memory-mapped timer flags (ACPI 6.5 Table 5.129).
public struct GtFrameFlags: Equatable, Sendable {
    public var rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// The interrupt is edge triggered (else level).
    public var edgeTriggered: Bool { rawValue & 1 != 0 }

    /// The interrupt is active low (else active high).
    public var activeLow: Bool { rawValue & 2 != 0 }
}

/// One GT block timer frame.
public struct GtFrame: Equatable, Sendable {
    /// The frame number (0–7).
    public var frameNumber: UInt8
    /// Physical address of the `CNTBaseN` frame.
    public var cntBase: UInt64
    /// Physical address of the `CNTEL0BaseN` frame, or all-ones if absent.
    public var cntEl0Base: UInt64
    /// The physical timer interrupt.
    public var physicalGsiv: UInt32
    /// The physical timer's trigger mode and polarity.
    public var physicalFlags: GtFrameFlags
    /// The virtual timer interrupt (0 if not implemented).
    public var virtualGsiv: UInt32
    /// The virtual timer's trigger mode and polarity.
    public var virtualFlags: GtFrameFlags
    /// The frame is secure.
    public var secure: Bool
    /// The frame keeps counting in all power states.
    public var alwaysOn: Bool

    public init(
        frameNumber: UInt8, cntBase: UInt64, cntEl0Base: UInt64, physicalGsiv: UInt32,
        physicalFlags: GtFrameFlags, virtualGsiv: UInt32, virtualFlags: GtFrameFlags,
        secure: Bool, alwaysOn: Bool
    ) {
        self.frameNumber = frameNumber
        self.cntBase = cntBase
        self.cntEl0Base = cntEl0Base
        self.physicalGsiv = physicalGsiv
        self.physicalFlags = physicalFlags
        self.virtualGsiv = virtualGsiv
        self.virtualFlags = virtualFlags
        self.secure = secure
        self.alwaysOn = alwaysOn
    }
}

/// An SBSA generic watchdog.
public struct Watchdog: Equatable, Sendable {
    /// Physical address of the refresh frame.
    public var refreshFrame: UInt64
    /// Physical address of the control frame.
    public var controlFrame: UInt64
    /// The watchdog interrupt.
    public var gsiv: UInt32
    /// The interrupt is edge triggered (else level).
    public var edgeTriggered: Bool
    /// The interrupt is active low (else active high).
    public var activeLow: Bool
    /// The watchdog is secure.
    public var secure: Bool

    public init(
        refreshFrame: UInt64, controlFrame: UInt64, gsiv: UInt32, edgeTriggered: Bool,
        activeLow: Bool, secure: Bool
    ) {
        self.refreshFrame = refreshFrame
        self.controlFrame = controlFrame
        self.gsiv = gsiv
        self.edgeTriggered = edgeTriggered
        self.activeLow = activeLow
        self.secure = secure
    }
}

@_lifetime(copy raw)
private func decode(_ raw: borrowing Raw) throws(AcpiError) -> PlatformTimer {
    let f = Fields(raw.bytes, short)
    switch raw.kind {
    case 0:
        let cntCtlBase = try f.u64(4)
        guard let count = Int(exactly: try f.u32(12)), let off = Int(exactly: try f.u32(16)) else {
            throw short
        }
        let (n, overflow) = count.multipliedReportingOverflow(by: gtFrameLength)
        guard !overflow, let rest = raw.bytes.get(from: off), let frames = rest.get(0, n) else {
            throw short
        }
        return .gtBlock(GtBlock(cntCtlBase: cntCtlBase, frameBytes: frames))
    case 1:
        let flags = try f.u32(24)
        return .watchdog(
            Watchdog(
                refreshFrame: try f.u64(4),
                controlFrame: try f.u64(12),
                gsiv: try f.u32(20),
                edgeTriggered: flags & 1 != 0,
                activeLow: flags & 2 != 0,
                secure: flags & 4 != 0))
    case let kind:
        return .other(kind: kind, bytes: raw.bytes)
    }
}

private func frame(_ b: Span<UInt8>) -> GtFrame? {
    let f = Fields(b, short)
    guard let common = try? f.u32(36),
        let frameNumber = try? f.u8(0),
        let cntBase = try? f.u64(4),
        let cntEl0Base = try? f.u64(12),
        let physicalGsiv = try? f.u32(20),
        let physicalFlags = try? f.u32(24),
        let virtualGsiv = try? f.u32(28),
        let virtualFlags = try? f.u32(32)
    else { return nil }
    return GtFrame(
        frameNumber: frameNumber,
        cntBase: cntBase,
        cntEl0Base: cntEl0Base,
        physicalGsiv: physicalGsiv,
        physicalFlags: GtFrameFlags(rawValue: physicalFlags),
        virtualGsiv: virtualGsiv,
        virtualFlags: GtFrameFlags(rawValue: virtualFlags),
        secure: common & 1 != 0,
        alwaysOn: common & 2 != 0)
}

extension Gtdt: Equatable {
    public static func == (a: borrowing Gtdt, b: borrowing Gtdt) -> Bool {
        a.revision == b.revision && a.bytes.contentEquals(b.bytes)
    }
}
