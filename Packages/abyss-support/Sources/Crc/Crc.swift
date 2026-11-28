// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crc (9a63d8e).
//
// CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320), as GPT, Ethernet, gzip
// and zlib use it; and CRC-32C (Castagnoli, reflected polynomial 0x82F63B78),
// as UFS check-hashes use it.
//
// The tables are "slicing by 8": entry `k * 256 + b` is the CRC of byte `b`
// followed by `k` zero bytes, so eight bytes go in one step of eight independent
// lookups instead of eight dependent ones. Rust builds them with a `const fn`.
// Swift has no compile-time evaluation, so `abyss tablegen` writes them as
// literals (Tables.swift), which land in .rodata at every optimisation level.
// They are flat, not nested: one element of a nested InlineArray global copies
// the whole outer array (rust-to-swift-idioms repro/p_copy.swift).

/// Continues reflected CRC state `c` over `data` with the slicing tables `t`.
@inlinable
func update(_ t: borrowing InlineArray<2048, UInt32>, _ c: UInt32, _ data: Span<UInt8>) -> UInt32 {
    var c = c
    var i = 0
    let words = data.count & ~7
    while i < words {
        let lo = c ^ (UInt32(data[i]) | UInt32(data[i + 1]) << 8
            | UInt32(data[i + 2]) << 16 | UInt32(data[i + 3]) << 24)
        c = t[7 * 256 + Int(lo & 0xff)]
            ^ t[6 * 256 + Int((lo >> 8) & 0xff)]
            ^ t[5 * 256 + Int((lo >> 16) & 0xff)]
            ^ t[4 * 256 + Int(lo >> 24)]
            ^ t[3 * 256 + Int(data[i + 4])]
            ^ t[2 * 256 + Int(data[i + 5])]
            ^ t[1 * 256 + Int(data[i + 6])]
            ^ t[Int(data[i + 7])]
        i &+= 8
    }
    while i < data.count {
        c = t[Int(UInt8(truncatingIfNeeded: c) ^ data[i])] ^ (c >> 8)
        i &+= 1
    }
    return c
}

/// An incremental CRC-32 computation.
@frozen
public struct Crc32: Sendable {
    @usableFromInline var state: UInt32

    /// Starts a new checksum.
    @inlinable
    public init() { state = ~0 }

    /// Feeds more data.
    @inlinable
    public mutating func update(_ data: Span<UInt8>) {
        state = Crc.update(crc32Table, state, data)
    }

    /// The checksum of everything fed so far.
    @inlinable
    public func finish() -> UInt32 { ~state }
}

/// The CRC-32 of `data` in one call.
@inlinable
public func crc32(_ data: Span<UInt8>) -> UInt32 {
    var c = Crc32()
    c.update(data)
    return c.finish()
}

/// Continues CRC-32C `crc` over `data` as FreeBSD's `calculate_crc32c` does:
/// from the caller's starting value (`~0` to begin), with no final inversion.
@inlinable
public func crc32c(_ crc: UInt32, _ data: Span<UInt8>) -> UInt32 {
    update(crc32cTable, crc, data)
}
