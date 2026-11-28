// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/addr (9a63d8e).
//
// Address and size types shared by the loader, the kernel, and the pure
// libraries below both. Physical and virtual addresses never mix: there is no
// arithmetic between them, and converting one into the other goes through an
// explicit mapping (the DMAP, a page-table walk) owned by whoever knows it.
//
// Rust's `address!` macro stamped out two newtypes. Here one generic struct is
// tagged by an uninhabited space type, so the operators are written once
// (rust-to-swift-idioms guide §2.2). The tag costs nothing in Embedded: the
// value is a bare UInt64 after specialisation (repro/p_sketches.swift).
//
// Difference from Rust: `+` and `-` trap on overflow in every build. Rust's
// panic only in debug builds and wrap in release; use `adding(_:)` for the
// checked form.

/// The base page size on every supported architecture.
public let pageSize: UInt64 = 4096

/// Rounds `v` down to a multiple of `align`, which must be a power of two.
@inlinable
public func alignDown(_ v: UInt64, _ align: UInt64) -> UInt64 {
    assert(align.nonzeroBitCount == 1, "alignment is not a power of two")
    return v & ~(align &- 1)
}

/// Rounds `v` up to a multiple of `align`, which must be a power of two.
/// Returns nil on overflow.
@inlinable
public func alignUp(_ v: UInt64, _ align: UInt64) -> UInt64? {
    assert(align.nonzeroBitCount == 1, "alignment is not a power of two")
    let (x, overflow) = v.addingReportingOverflow(align &- 1)
    return overflow ? nil : x & ~(align &- 1)
}

/// The space an address belongs to. Only `Physical` and `Virtual` conform.
public protocol AddressSpace {}

/// Physical (bus) addresses.
public enum Physical: AddressSpace {}

/// Virtual addresses, in some address space.
public enum Virtual: AddressSpace {}

/// An address in `Space`.
@frozen
public struct Address<Space: AddressSpace>: Hashable, Comparable, Sendable, BitwiseCopyable {
    @usableFromInline let raw: UInt64

    /// The zero address.
    public static var zero: Self { Self(0) }

    /// Wraps a raw address.
    @inlinable
    public init(_ raw: UInt64) { self.raw = raw }

    /// The raw address.
    @inlinable
    public var value: UInt64 { raw }

    /// Rounds down to `align` (a power of two).
    @inlinable
    public func alignedDown(_ align: UInt64) -> Self { Self(alignDown(raw, align)) }

    /// Rounds up to `align` (a power of two), or nil on overflow.
    @inlinable
    public func alignedUp(_ align: UInt64) -> Self? { alignUp(raw, align).map(Self.init) }

    /// Whether the address is a multiple of `align` (a power of two).
    @inlinable
    public func isAligned(_ align: UInt64) -> Bool { raw & (align &- 1) == 0 }

    /// `self + n`, or nil on overflow.
    @inlinable
    public func adding(_ n: UInt64) -> Self? {
        let (v, overflow) = raw.addingReportingOverflow(n)
        return overflow ? nil : Self(v)
    }

    /// The distance from `base` up to `self`, or nil if `self` is below `base`.
    @inlinable
    public func offset(from base: Self) -> UInt64? { raw >= base.raw ? raw &- base.raw : nil }

    @inlinable
    public static func < (a: Self, b: Self) -> Bool { a.raw < b.raw }

    @inlinable
    public static func + (a: Self, n: UInt64) -> Self { Self(a.raw + n) }

    @inlinable
    public static func - (a: Self, n: UInt64) -> Self { Self(a.raw - n) }
}

public typealias PhysAddr = Address<Physical>
public typealias VirtAddr = Address<Virtual>

/// A half-open range of physical addresses.
@frozen
public struct PhysRange: Hashable, Sendable {
    /// First address in the range.
    public var start: PhysAddr
    /// One past the last address.
    public var end: PhysAddr

    @inlinable
    public init(start: PhysAddr, end: PhysAddr) {
        self.start = start
        self.end = end
    }

    /// The range `[start, start + length)`, or nil if it wraps.
    @inlinable
    public init?(start: PhysAddr, length: UInt64) {
        guard let end = start.adding(length) else { return nil }
        self.init(start: start, end: end)
    }

    /// Length in bytes.
    @inlinable
    public var length: UInt64 { end.value >= start.value ? end.value &- start.value : 0 }

    /// Whether the range is empty.
    @inlinable
    public var isEmpty: Bool { length == 0 }

    /// Whether `a` lies inside the range.
    @inlinable
    public func contains(_ a: PhysAddr) -> Bool { a >= start && a < end }
}

// Text forms are host-only: the kernel has no String (ADR-0004). Kernel code
// reports an address through a TextOutput instead (to come with the Fmt module).
#if !hasFeature(Embedded)
extension Address: CustomStringConvertible, CustomDebugStringConvertible {
    /// `0x` and 16 hex digits, as Rust's `Display` (`{:#018x}`).
    public var description: String {
        let hex = String(raw, radix: 16)
        return "0x" + String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// `PhysAddr(0x10)` or `VirtAddr(0x10)`, as Rust's `Debug`.
    public var debugDescription: String {
        (Space.self == Physical.self ? "PhysAddr" : "VirtAddr") + "(0x" + String(raw, radix: 16) + ")"
    }
}
#endif
