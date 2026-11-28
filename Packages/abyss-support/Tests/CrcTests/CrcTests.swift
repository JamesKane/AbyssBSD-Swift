// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust lib/crc's #[test]s (9a63d8e).
import Crc
import Testing

private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

@Test func crc32cCheckValue() {
    // CRC-32C's standard check value inverts at both ends.
    let all = bytes("123456789")
    #expect(crc32c(~0, all.span) ^ ~0 == 0xE306_9283)
    #expect(crc32c(crc32c(~0, bytes("1234").span), bytes("56789").span) == crc32c(~0, all.span))
}

@Test func checkValue() {
    // The standard check input for CRC-32/ISO-HDLC.
    #expect(crc32(bytes("123456789").span) == 0xCBF4_3926)
}

/// The byte-at-a-time CRC the tables speed up.
private func bytewise(_ poly: UInt32, _ c: UInt32, _ data: ArraySlice<UInt8>) -> UInt32 {
    var c = c
    for b in data {
        c ^= UInt32(b)
        for _ in 0..<8 { c = c & 1 != 0 ? poly ^ (c >> 1) : c >> 1 }
    }
    return c
}

@Test func slicingMatchesBytewise() {
    let data = (0..<300).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }
    for start in 0..<9 {
        for end in start..<data.count {
            let d = Array(data[start..<end])
            #expect(crc32c(~0, d.span) == bytewise(0x82F6_3B78, ~0, d[...]))
            #expect(crc32(d.span) == ~bytewise(0xEDB8_8320, ~0, d[...]))
        }
    }
}

@Test func emptyInput() {
    #expect(crc32([UInt8]().span) == 0)
}

@Test func incrementalMatchesOneShot() {
    var c = Crc32()
    c.update(bytes("1234").span)
    c.update(bytes("56789").span)
    #expect(c.finish() == crc32(bytes("123456789").span))
}
