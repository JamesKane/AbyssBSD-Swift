// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust lib/guid (9a63d8e): v1.rs's #[test]s.
import Guid
import Testing

private let gregorianOffset: UInt64 = 0x01B2_1DD2_1381_4000

private typealias Uuid = InlineArray<16, UInt8>

private func fields(_ u: Uuid) -> (UInt32, UInt16, UInt16, UInt16, [UInt8]) {
    // Host byte order: little-endian on both targets.
    let low = UInt32(u[0]) | UInt32(u[1]) << 8 | UInt32(u[2]) << 16 | UInt32(u[3]) << 24
    let mid = UInt16(u[4]) | UInt16(u[5]) << 8
    let hi = UInt16(u[6]) | UInt16(u[7]) << 8
    let seq = UInt16(u[8]) << 8 | UInt16(u[9])
    return (low, mid, hi, seq, (10..<16).map { u[$0] })
}

private func mac(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8, _ e: UInt8, _ f: UInt8)
    -> InlineArray<6, UInt8>
{
    [a, b, c, d, e, f]
}

private func make(_ n: Int) -> [Uuid] { Array(repeating: Uuid(repeating: 0), count: n) }

private func gen(
    _ g: inout V1.Generator, _ now: UInt64, _ r: () -> UInt32, _ out: inout [Uuid]
) {
    var span = out.mutableSpan
    g.generate(now: now, random: r, into: &span)
}

@Test func clockCountsFromTheGregorianReform() {
    #expect(V1.clock(unixSecs: 0, nanos: 0) == gregorianOffset)
    #expect(V1.clock(unixSecs: 1, nanos: 250) == gregorianOffset + 10_000_000 + 2)
}

@Test func versionVariantAndConsecutiveTimes() {
    var g = V1.Generator()
    var out = make(3)
    let now = V1.clock(unixSecs: 1_700_000_000, nanos: 0)
    gen(&g, now, { 0x1234_5678 }, &out)
    for k in 0..<out.count {
        let (low, mid, hi, seq, node) = fields(out[k])
        let t = UInt64(low) | UInt64(mid) << 32 | UInt64(hi & 0xfff) << 48
        #expect(t == now + UInt64(k))
        #expect(hi >> 12 == 1, "version 1")
        #expect(seq >> 14 == 0b10, "the RFC 4122 variant")
        #expect(seq & 0x3fff == 0x1678 & 0x3fff)
        // A made-up node is multicast.
        #expect(node[0] & 1 == 1)
    }
}

@Test func aClockThatDidNotMoveTakesTheNextSequence() {
    var g = V1.Generator()
    var a = make(2)
    let now = V1.clock(unixSecs: 100, nanos: 0)
    gen(&g, now, { 7 }, &a)
    var b = make(1)
    // Before the end of the last batch: the sequence moves on.
    gen(&g, now + 1, { 7 }, &b)
    #expect(fields(b[0]).3 & 0x3fff == 8)
    // Past it: the sequence stays.
    gen(&g, now + 5, { 7 }, &b)
    #expect(fields(b[0]).3 & 0x3fff == 8)
}

@Test func aRegisteredAddressBecomesTheNode() throws {
    var g = V1.Generator()
    var u = make(1)
    gen(&g, V1.clock(unixSecs: 5, nanos: 0), { 1 }, &u)
    let m = mac(0x58, 0x9c, 0xfc, 0x00, 0x00, 0x01)
    try g.etherAdd(m)
    #expect(throws: V1.EtherError.exists) { try g.etherAdd(m) }
    #expect(throws: V1.EtherError.invalid) { try g.etherAdd(mac(0x02, 0, 0, 0, 0, 1)) }
    #expect(throws: V1.EtherError.invalid) { try g.etherAdd(mac(0, 0, 0, 0, 0, 0)) }
    gen(&g, V1.clock(unixSecs: 6, nanos: 0), { 0x55 }, &u)
    #expect(fields(u[0]).4 == [0x58, 0x9c, 0xfc, 0x00, 0x00, 0x01])
    // A new node starts the sequence over.
    #expect(fields(u[0]).3 & 0x3fff == 0x55)
    try g.etherDel(m)
    #expect(throws: V1.EtherError.absent) { try g.etherDel(m) }
    // The made-up node is back.
    gen(&g, V1.clock(unixSecs: 7, nanos: 0), { 0x55 }, &u)
    #expect(fields(u[0]).4[0] & 1 == 1)
}

@Test func fourAddressesAtMost() throws {
    var g = V1.Generator()
    for i in 1...4 {
        try g.etherAdd(mac(0x10, 0, 0, 0, 0, UInt8(i)))
    }
    #expect(throws: V1.EtherError.full) { try g.etherAdd(mac(0x10, 0, 0, 0, 0, 9)) }
}
