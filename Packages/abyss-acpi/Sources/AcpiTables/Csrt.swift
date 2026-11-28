// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/acpi-tables/src/csrt.rs (9a63d8e).
//
// Core System Resource Table (Microsoft's CSRT specification): resource
// groups for SoC blocks that have no other description, such as the DMA
// controllers whose request lines `_CRS` `FixedDMA` descriptors name.
//
// A group is a header, vendor-defined shared information, and resource
// descriptors (each a length, a type, a subtype, and a UID). For a DMA
// controller group, the shared information this parser interprets
// (`ResourceGroup.dmaController`) is the layout CIX's firmware uses,
// as Intel's does: the controller's MMIO base, its interrupt, its channel
// count, and the range of request lines it serves.
//
// Differences from Rust: `parse` is `Csrt(parsing:)`; `groups()` and `resources()`
// return `Groups` and `Resources`, whose `next()` throws (Lib.swift). Sizes taken
// from u32 fields are `Int`, so `GROUP_HEADER + shared` cannot overflow.

/// A group header's length: length, vendor, subvendor, device, subdevice,
/// revision, reserved, shared information length.
private let groupHeader = 24
/// A resource descriptor header's length.
private let resourceHeader = 12
/// The DMA shared-information layout's length.
private let dmaSharedInfo = 28

/// A parsed CSRT. Equal when the group bytes are.
public struct Csrt: ~Escapable {
    private let groupBytes: Span<UInt8>

    /// Parses a CSRT.
    ///
    /// - Throws: `.badSignature` for another table.
    @_lifetime(copy t)
    public init(parsing t: Sdt) throws(AcpiError) {
        if t.signature != .csrt {
            throw .badSignature
        }
        groupBytes = t.bytes.tail(from: headerLength)
    }

    /// The resource groups. A group whose length runs past the table, or is
    /// shorter than its header, throws and ends the list.
    @_lifetime(copy self)
    public func groups() -> Groups {
        Groups(groupBytes)
    }

    /// The list `groups()` returns.
    public struct Groups: ~Escapable {
        private var rest: Span<UInt8>

        @_lifetime(copy rest)
        fileprivate init(_ rest: Span<UInt8>) {
            self.rest = rest
        }

        /// The next group, `nil` at the end.
        @_lifetime(copy self)
        public mutating func next() throws(AcpiError) -> ResourceGroup? {
            if rest.count == 0 { return nil }
            do {
                let (g, len) = try group(rest)
                rest = rest.tail(from: len)
                return g
            } catch {
                rest = Span<UInt8>()
                throw error
            }
        }
    }
}

/// One resource group.
public struct ResourceGroup: ~Escapable {
    /// Vendor ID: four ASCII characters, little-endian (`"CIX "`).
    public let vendor: UInt32
    /// Subvendor ID.
    public let subvendor: UInt32
    /// Device ID.
    public let device: UInt16
    /// Subdevice ID.
    public let subdevice: UInt16
    /// Revision.
    public let revision: UInt16
    /// The vendor-defined shared information.
    public let sharedInfo: Span<UInt8>
    fileprivate let descriptors: Span<UInt8>

    @_lifetime(copy sharedInfo, copy descriptors)
    fileprivate init(
        vendor: UInt32, subvendor: UInt32, device: UInt16, subdevice: UInt16, revision: UInt16,
        sharedInfo: Span<UInt8>, descriptors: Span<UInt8>
    ) {
        self.vendor = vendor
        self.subvendor = subvendor
        self.device = device
        self.subdevice = subdevice
        self.revision = revision
        self.sharedInfo = sharedInfo
        self.descriptors = descriptors
    }
}

extension ResourceGroup: Equatable {
    public static func == (a: borrowing ResourceGroup, b: borrowing ResourceGroup) -> Bool {
        a.vendor == b.vendor && a.subvendor == b.subvendor && a.device == b.device
            && a.subdevice == b.subdevice && a.revision == b.revision
            && a.sharedInfo.contentEquals(b.sharedInfo)
            && a.descriptors.contentEquals(b.descriptors)
    }
}

/// One resource descriptor of a group.
public struct Resource: ~Escapable {
    /// Resource type (1 interrupt, 2 timer, 3 DMA, 4 cache).
    public let kind: UInt16
    /// Subtype (for DMA: 0 channel, 1 controller).
    public let subtype: UInt16
    /// Unique ID within the group.
    public let uid: UInt32
    /// The vendor-defined data after the header.
    public let data: Span<UInt8>

    @_lifetime(copy data)
    public init(kind: UInt16, subtype: UInt16, uid: UInt32, data: Span<UInt8>) {
        self.kind = kind
        self.subtype = subtype
        self.uid = uid
        self.data = data
    }
}

extension Resource: Equatable {
    public static func == (a: borrowing Resource, b: borrowing Resource) -> Bool {
        a.kind == b.kind && a.subtype == b.subtype && a.uid == b.uid
            && a.data.contentEquals(b.data)
    }
}

/// A DMA controller, from its group's shared information.
public struct DmaController: Equatable, Sendable {
    /// The controller's MMIO base.
    public var mmioBase: UInt64
    /// Its interrupt (GSI).
    public var gsi: UInt32
    /// Number of channels.
    public var channels: UInt8
    /// DMA address width in bits.
    public var addressWidth: UInt8
    /// The first request line it serves.
    public var baseRequestLine: UInt16
    /// How many request lines it serves.
    public var requestLines: UInt16

    public init(
        mmioBase: UInt64, gsi: UInt32, channels: UInt8, addressWidth: UInt8,
        baseRequestLine: UInt16, requestLines: UInt16
    ) {
        self.mmioBase = mmioBase
        self.gsi = gsi
        self.channels = channels
        self.addressWidth = addressWidth
        self.baseRequestLine = baseRequestLine
        self.requestLines = requestLines
    }

    /// Whether it serves request line `line`.
    public func serves(_ line: UInt16) -> Bool {
        // Both operands are at most 0xffff, so the sum fits in a UInt32.
        line >= baseRequestLine && UInt32(line) < UInt32(baseRequestLine) + UInt32(requestLines)
    }
}

@_lifetime(copy b)
private func group(_ b: Span<UInt8>) throws(AcpiError) -> (ResourceGroup, Int) {
    let bad = AcpiError.malformed(.csrtResourceGroup)
    guard let len32 = u32At(b, 0), let len = Int(exactly: len32),
        let shared32 = u32At(b, 20), let shared = Int(exactly: shared32)
    else { throw bad }
    // `shared` is below 2^32, so the sum cannot overflow.
    if len < groupHeader || len > b.count || groupHeader + shared > len {
        throw bad
    }
    guard let vendor = u32At(b, 4), let subvendor = u32At(b, 8), let device = u16At(b, 12),
        let subdevice = u16At(b, 14), let revision = u16At(b, 16),
        let sharedInfo = b.get(groupHeader, groupHeader + shared),
        let descriptors = b.get(groupHeader + shared, len)
    else { throw bad }
    return (
        ResourceGroup(
            vendor: vendor, subvendor: subvendor, device: device, subdevice: subdevice,
            revision: revision, sharedInfo: sharedInfo, descriptors: descriptors),
        len
    )
}

extension ResourceGroup {
    /// The group's resource descriptors. One whose length is shorter than
    /// its header or runs past the group throws and ends the list.
    @_lifetime(copy self)
    public func resources() -> Resources {
        Resources(descriptors)
    }

    /// The list `resources()` returns.
    public struct Resources: ~Escapable {
        private var rest: Span<UInt8>

        @_lifetime(copy rest)
        fileprivate init(_ rest: Span<UInt8>) {
            self.rest = rest
        }

        /// The next descriptor, `nil` at the end.
        @_lifetime(copy self)
        public mutating func next() throws(AcpiError) -> Resource? {
            if rest.count == 0 { return nil }
            let bad = AcpiError.malformed(.csrtResourceDescriptor)
            guard let len32 = u32At(rest, 0), let len = Int(exactly: len32),
                len >= resourceHeader, len <= rest.count,
                let kind = u16At(rest, 4), let subtype = u16At(rest, 6), let uid = u32At(rest, 8),
                let data = rest.get(resourceHeader, len)
            else {
                rest = Span<UInt8>()
                throw bad
            }
            let r = Resource(kind: kind, subtype: subtype, uid: uid, data: data)
            rest = rest.tail(from: len)
            return r
        }
    }

    /// The group's shared information read as a DMA controller's, or
    /// `nil` if it is too short for that layout or names no request
    /// lines.
    public var dmaController: DmaController? {
        let s = sharedInfo
        if s.count < dmaSharedInfo {
            return nil
        }
        guard let lo = u32At(s, 4), let hi = u32At(s, 8), let gsi = u32At(s, 12),
            let base = u16At(s, 20), let lines = u16At(s, 22)
        else { return nil }
        let c = DmaController(
            mmioBase: UInt64(hi) << 32 | UInt64(lo),
            gsi: gsi,
            channels: s[18],
            addressWidth: s[19],
            baseRequestLine: base,
            requestLines: lines)
        return c.requestLines > 0 ? c : nil
    }
}

extension Csrt: Equatable {
    public static func == (a: borrowing Csrt, b: borrowing Csrt) -> Bool {
        a.groupBytes.contentEquals(b.groupBytes)
    }
}
