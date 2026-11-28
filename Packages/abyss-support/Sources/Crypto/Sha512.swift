// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/sha512.rs (9a63d8e).
//
// SHA-512 and SHA-384 (FIPS 180-4 §6.4, §6.5).
//
// Differences from Rust:
// - `new()` is `init()`; the `Hash` impls are conformances whose `finish(into:)`
//   copies the digest out. `State` is `Sha512State`, internal to the module.
// - The derived `Debug` is dropped (see Crypto.swift).
// - `K`, `IV512` and `IV384` are flat `InlineArray` literals.
// - The `output::<N>` helper is `sha512Output(_:)` writing into an
//   `InlineArray<N, UInt8>` with `N / 8` words (`sha512Output`).

/// The SHA-512 compression state, shared by SHA-512 and SHA-384.
struct Sha512State: Sendable {
    var h: InlineArray<8, UInt64>
    var block: InlineArray<128, UInt8>
    var fill: Int
    var len: UInt128

    init(_ h: InlineArray<8, UInt64>) {
        self.h = h
        block = InlineArray(repeating: 0)
        fill = 0
        len = 0
    }

    mutating func update(_ data: Span<UInt8>) {
        len = len &+ UInt128(data.count)
        var pos = 0
        if fill != 0 {
            let n = min(128 - fill, data.count)
            var i = 0
            while i < n {
                block[fill + i] = data[i]
                i += 1
            }
            fill += n
            pos = n
            if fill < 128 { return }
            let b = block
            compress(b.span, 0)
            fill = 0
        }
        while pos + 128 <= data.count {
            compress(data, pos)
            pos += 128
        }
        let rest = data.count - pos
        var i = 0
        while i < rest {
            block[i] = data[pos + i]
            i += 1
        }
        fill = rest
    }

    consuming func finish() -> InlineArray<8, UInt64> {
        let bits = len &* 8
        let pad = InlineArray<128, UInt8>(repeating: 0)
        let one: InlineArray<1, UInt8> = [0x80]
        update(one.span)
        if fill > 112 {
            update(pad.span.extracting(0..<128 - fill))
        }
        update(pad.span.extracting(0..<112 - fill))
        var tail = InlineArray<16, UInt8>(repeating: 0)
        storeBE128(&tail, 0, bits)
        update(tail.span)
        return h
    }

    private mutating func compress(_ b: Span<UInt8>, _ o: Int) {
        var w = InlineArray<80, UInt64>(repeating: 0)
        var i = 0
        while i < 16 {
            w[i] = loadBE64(b, o + 8 * i)
            i += 1
        }
        i = 16
        while i < 80 {
            let x = w[i - 15]
            let y = w[i - 2]
            let s0 = rotr64(x, 1) ^ rotr64(x, 8) ^ (x >> 7)
            let s1 = rotr64(y, 19) ^ rotr64(y, 61) ^ (y >> 6)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            i += 1
        }
        var a = h[0], bb = h[1], c = h[2], d = h[3]
        var e = h[4], f = h[5], g = h[6], hh = h[7]
        i = 0
        while i < 80 {
            let s1 = rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)
            let ch = (e & f) ^ (~e & g)
            let t1 = hh &+ s1 &+ ch &+ sha512K[i] &+ w[i]
            let s0 = rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)
            let maj = (a & bb) ^ (a & c) ^ (bb & c)
            let t2 = s0 &+ maj
            hh = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = bb
            bb = a
            a = t1 &+ t2
            i += 1
        }
        h[0] = h[0] &+ a
        h[1] = h[1] &+ bb
        h[2] = h[2] &+ c
        h[3] = h[3] &+ d
        h[4] = h[4] &+ e
        h[5] = h[5] &+ f
        h[6] = h[6] &+ g
        h[7] = h[7] &+ hh
    }
}

/// The first `N / 8` state words, big-endian.
func sha512Output<let N: Int>(_ h: InlineArray<8, UInt64>) -> InlineArray<N, UInt8> {
    var out = InlineArray<N, UInt8>(repeating: 0)
    var i = 0
    while i < N / 8 {
        storeBE64(&out, 8 * i, h[i])
        i += 1
    }
    return out
}

/// A SHA-512 computation in progress.
public struct Sha512: Hash, Sendable {
    var state: Sha512State

    public static var blockLength: Int { 128 }
    public static var digestLength: Int { 64 }

    public init() { state = Sha512State(sha512IV512) }

    public mutating func update(_ data: Span<UInt8>) { state.update(data) }

    public consuming func finish() -> InlineArray<64, UInt8> {
        sha512Output(state.finish())
    }

    public consuming func finish(into out: inout MutableSpan<UInt8>) {
        let d = finish()
        var i = 0
        while i < 64 {
            out[i] = d[i]
            i += 1
        }
    }
}

/// A SHA-384 computation in progress.
public struct Sha384: Hash, Sendable {
    var state: Sha512State

    public static var blockLength: Int { 128 }
    public static var digestLength: Int { 48 }

    public init() { state = Sha512State(sha512IV384) }

    public mutating func update(_ data: Span<UInt8>) { state.update(data) }

    public consuming func finish() -> InlineArray<48, UInt8> {
        sha512Output(state.finish())
    }

    public consuming func finish(into out: inout MutableSpan<UInt8>) {
        let d = finish()
        var i = 0
        while i < 48 {
            out[i] = d[i]
            i += 1
        }
    }
}

let sha512K: InlineArray<80, UInt64> = [
    0x428a_2f98_d728_ae22, 0x7137_4491_23ef_65cd, 0xb5c0_fbcf_ec4d_3b2f, 0xe9b5_dba5_8189_dbbc,
    0x3956_c25b_f348_b538, 0x59f1_11f1_b605_d019, 0x923f_82a4_af19_4f9b, 0xab1c_5ed5_da6d_8118,
    0xd807_aa98_a303_0242, 0x1283_5b01_4570_6fbe, 0x2431_85be_4ee4_b28c, 0x550c_7dc3_d5ff_b4e2,
    0x72be_5d74_f27b_896f, 0x80de_b1fe_3b16_96b1, 0x9bdc_06a7_25c7_1235, 0xc19b_f174_cf69_2694,
    0xe49b_69c1_9ef1_4ad2, 0xefbe_4786_384f_25e3, 0x0fc1_9dc6_8b8c_d5b5, 0x240c_a1cc_77ac_9c65,
    0x2de9_2c6f_592b_0275, 0x4a74_84aa_6ea6_e483, 0x5cb0_a9dc_bd41_fbd4, 0x76f9_88da_8311_53b5,
    0x983e_5152_ee66_dfab, 0xa831_c66d_2db4_3210, 0xb003_27c8_98fb_213f, 0xbf59_7fc7_beef_0ee4,
    0xc6e0_0bf3_3da8_8fc2, 0xd5a7_9147_930a_a725, 0x06ca_6351_e003_826f, 0x1429_2967_0a0e_6e70,
    0x27b7_0a85_46d2_2ffc, 0x2e1b_2138_5c26_c926, 0x4d2c_6dfc_5ac4_2aed, 0x5338_0d13_9d95_b3df,
    0x650a_7354_8baf_63de, 0x766a_0abb_3c77_b2a8, 0x81c2_c92e_47ed_aee6, 0x9272_2c85_1482_353b,
    0xa2bf_e8a1_4cf1_0364, 0xa81a_664b_bc42_3001, 0xc24b_8b70_d0f8_9791, 0xc76c_51a3_0654_be30,
    0xd192_e819_d6ef_5218, 0xd699_0624_5565_a910, 0xf40e_3585_5771_202a, 0x106a_a070_32bb_d1b8,
    0x19a4_c116_b8d2_d0c8, 0x1e37_6c08_5141_ab53, 0x2748_774c_df8e_eb99, 0x34b0_bcb5_e19b_48a8,
    0x391c_0cb3_c5c9_5a63, 0x4ed8_aa4a_e341_8acb, 0x5b9c_ca4f_7763_e373, 0x682e_6ff3_d6b2_b8a3,
    0x748f_82ee_5def_b2fc, 0x78a5_636f_4317_2f60, 0x84c8_7814_a1f0_ab72, 0x8cc7_0208_1a64_39ec,
    0x90be_fffa_2363_1e28, 0xa450_6ceb_de82_bde9, 0xbef9_a3f7_b2c6_7915, 0xc671_78f2_e372_532b,
    0xca27_3ece_ea26_619c, 0xd186_b8c7_21c0_c207, 0xeada_7dd6_cde0_eb1e, 0xf57d_4f7f_ee6e_d178,
    0x06f0_67aa_7217_6fba, 0x0a63_7dc5_a2c8_98a6, 0x113f_9804_bef9_0dae, 0x1b71_0b35_131c_471b,
    0x28db_77f5_2304_7d84, 0x32ca_ab7b_40c7_2493, 0x3c9e_be0a_15c9_bebc, 0x431d_67c4_9c10_0d4c,
    0x4cc5_d4be_cb3e_42b6, 0x597f_299c_fc65_7e2a, 0x5fcb_6fab_3ad6_faec, 0x6c44_198c_4a47_5817,
]
let sha512IV512: InlineArray<8, UInt64> = [
    0x6a09_e667_f3bc_c908, 0xbb67_ae85_84ca_a73b, 0x3c6e_f372_fe94_f82b, 0xa54f_f53a_5f1d_36f1,
    0x510e_527f_ade6_82d1, 0x9b05_688c_2b3e_6c1f, 0x1f83_d9ab_fb41_bd6b, 0x5be0_cd19_137e_2179,
]
let sha512IV384: InlineArray<8, UInt64> = [
    0xcbbb_9d5d_c105_9ed8, 0x629a_292a_367c_d507, 0x9159_015a_3070_dd17, 0x152f_ecd8_f70e_5939,
    0x6733_2667_ffc0_0b31, 0x8eb4_4a87_6858_1511, 0xdb0c_2e0d_64f9_8fa7, 0x47b5_481d_befa_4fa4,
]
