// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust lib/addr's #[test]s (9a63d8e).
import Addr
import Testing

@Test func alignment() {
    #expect(alignDown(0x1fff, pageSize) == 0x1000)
    #expect(alignUp(0x1001, pageSize) == 0x2000)
    #expect(alignUp(0x2000, pageSize) == 0x2000)
    #expect(alignUp(.max, pageSize) == nil)
    #expect(PhysAddr(0x20_0000).isAligned(0x20_0000))
    #expect(!VirtAddr(0x20_1000).isAligned(0x20_0000))
}

@Test func ranges() throws {
    let r = try #require(PhysRange(start: PhysAddr(0x1000), length: 0x2000))
    #expect(r.length == 0x2000)
    #expect(r.contains(PhysAddr(0x2fff)))
    #expect(!r.contains(PhysAddr(0x3000)))
    #expect(PhysRange(start: PhysAddr(.max), length: 2) == nil)
    #expect(VirtAddr(0x5000).offset(from: VirtAddr(0x1000)) == 0x4000)
    #expect(String(reflecting: PhysAddr(0x10)) == "PhysAddr(0x10)")
}

// Not in the Rust tests: the text forms and checked arithmetic this port adds.
@Test func textAndCheckedArithmetic() {
    #expect(PhysAddr(0x10).description == "0x0000000000000010")
    #expect(String(reflecting: VirtAddr(0xff)) == "VirtAddr(0xff)")
    #expect(VirtAddr(.max).adding(1) == nil)
    #expect(VirtAddr(0x1000).offset(from: VirtAddr(0x2000)) == nil)
    #expect(PhysAddr(0x1234).alignedDown(0x1000) == PhysAddr(0x1000))
    #expect(PhysAddr(.max).alignedUp(0x1000) == nil)
}
