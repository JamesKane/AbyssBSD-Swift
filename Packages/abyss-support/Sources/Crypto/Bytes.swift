// SPDX-License-Identifier: BSD-2-Clause
// New: byte and word helpers shared by the Crypto module's files (the Rust code uses
// `from_le_bytes`, `to_be_bytes`, `rotate_left`, `reverse_bits` and slice copies).

@inline(__always)
func rotl32(_ x: UInt32, _ n: UInt32) -> UInt32 { (x &<< n) | (x &>> (32 &- n)) }
@inline(__always)
func rotr32(_ x: UInt32, _ n: UInt32) -> UInt32 { (x &>> n) | (x &<< (32 &- n)) }
@inline(__always)
func rotl64(_ x: UInt64, _ n: UInt64) -> UInt64 { (x &<< n) | (x &>> (64 &- n)) }
@inline(__always)
func rotr64(_ x: UInt64, _ n: UInt64) -> UInt64 { (x &>> n) | (x &<< (64 &- n)) }

/// `u64::reverse_bits`, branch-free.
func reverseBits64(_ x: UInt64) -> UInt64 {
    var v = x
    v = ((v >> 1) & 0x5555_5555_5555_5555) | ((v & 0x5555_5555_5555_5555) << 1)
    v = ((v >> 2) & 0x3333_3333_3333_3333) | ((v & 0x3333_3333_3333_3333) << 2)
    v = ((v >> 4) & 0x0f0f_0f0f_0f0f_0f0f) | ((v & 0x0f0f_0f0f_0f0f_0f0f) << 4)
    v = ((v >> 8) & 0x00ff_00ff_00ff_00ff) | ((v & 0x00ff_00ff_00ff_00ff) << 8)
    v = ((v >> 16) & 0x0000_ffff_0000_ffff) | ((v & 0x0000_ffff_0000_ffff) << 16)
    return (v >> 32) | (v << 32)
}

// MARK: Loads from a Span

func loadLE32(_ s: Span<UInt8>, _ o: Int) -> UInt32 {
    UInt32(s[o]) | UInt32(s[o + 1]) << 8 | UInt32(s[o + 2]) << 16 | UInt32(s[o + 3]) << 24
}

func loadBE32(_ s: Span<UInt8>, _ o: Int) -> UInt32 {
    UInt32(s[o]) << 24 | UInt32(s[o + 1]) << 16 | UInt32(s[o + 2]) << 8 | UInt32(s[o + 3])
}

func loadLE64(_ s: Span<UInt8>, _ o: Int) -> UInt64 {
    var v: UInt64 = 0
    var i = 7
    while i >= 0 {
        v = v << 8 | UInt64(s[o + i])
        i -= 1
    }
    return v
}

func loadBE64(_ s: Span<UInt8>, _ o: Int) -> UInt64 {
    var v: UInt64 = 0
    var i = 0
    while i < 8 {
        v = v << 8 | UInt64(s[o + i])
        i += 1
    }
    return v
}

// MARK: Stores into an InlineArray

func storeLE32<let N: Int>(_ a: inout InlineArray<N, UInt8>, _ o: Int, _ v: UInt32) {
    var i = 0
    while i < 4 {
        a[o + i] = UInt8(truncatingIfNeeded: v >> UInt32(8 * i))
        i += 1
    }
}

func storeBE32<let N: Int>(_ a: inout InlineArray<N, UInt8>, _ o: Int, _ v: UInt32) {
    var i = 0
    while i < 4 {
        a[o + i] = UInt8(truncatingIfNeeded: v >> UInt32(24 - 8 * i))
        i += 1
    }
}

func storeLE64<let N: Int>(_ a: inout InlineArray<N, UInt8>, _ o: Int, _ v: UInt64) {
    var i = 0
    while i < 8 {
        a[o + i] = UInt8(truncatingIfNeeded: v >> UInt64(8 * i))
        i += 1
    }
}

func storeBE64<let N: Int>(_ a: inout InlineArray<N, UInt8>, _ o: Int, _ v: UInt64) {
    var i = 0
    while i < 8 {
        a[o + i] = UInt8(truncatingIfNeeded: v >> UInt64(56 - 8 * i))
        i += 1
    }
}

/// Constant shifts only: a variable 128-bit shift calls `__lshrti3`, which no Embedded
/// image supplies.
func storeBE128<let N: Int>(_ a: inout InlineArray<N, UInt8>, _ o: Int, _ v: UInt128) {
    storeBE64(&a, o, UInt64(truncatingIfNeeded: v >> 64))
    storeBE64(&a, o + 8, UInt64(truncatingIfNeeded: v))
}

// MARK: Zero fill

func zeroFill<let N: Int>(_ a: inout InlineArray<N, UInt8>) {
    var i = 0
    while i < N {
        a[i] = 0
        i += 1
    }
}
