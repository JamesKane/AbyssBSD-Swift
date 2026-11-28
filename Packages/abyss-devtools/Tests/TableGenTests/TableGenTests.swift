// SPDX-License-Identifier: BSD-2-Clause
import Testing
import TableGen

@Test func crcTablesMatchKnownEntries() {
    let t = crcSlicingTables(poly: 0xEDB8_8320)
    // zlib's crc_table[0][1], [0][255], and the zero entry of every slice.
    #expect(t[1] == 0x7707_3096)
    #expect(t[255] == 0x2D02_EF8D)
    for k in 0..<8 { #expect(t[k * 256] == 0) }
    #expect(crcSlicingTables(poly: 0x82F6_3B78)[1] == 0xF26B_8303)
}

@Test func literalLayout() {
    let s = swiftTable(name: "t", doc: "d", values: [1, 0xABCDEF01])
    #expect(s.contains("let t: InlineArray<2, UInt32> = ["))
    #expect(s.contains("0x00000001, 0xABCDEF01,"))
}
