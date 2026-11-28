// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust boot/bootproto layout.rs (9a63d8e).
import BootProto
import Testing

@Test func dmapRoundTrip() throws {
    let p = PhysAddr(0x1234_5000)
    let v = try #require(dmap(p))
    #expect(v.value == 0xffff_8000_1234_5000)
    #expect(dmapToPhys(v) == p)
    #expect(dmap(PhysAddr(dmapSize)) == nil)
    #expect(dmapToPhys(VirtAddr(kernelLinkBase)) == nil)
}

// Not in the Rust tests: its `const _` assertions, and the edges of the DMAP.
@Test func layoutInvariants() {
    #expect(dmapBase == 0xffff_8000_0000_0000)
    #expect(dmapBase + dmapSize <= kvaBase)
    #expect(kvaBase + kvaSize <= deviceWindowBase)
    #expect(deviceWindowBase + deviceWindowSize <= kernelLinkBase)
    #expect(!kernelLinkBase.addingReportingOverflow(kaslrAlign * kaslrSlots + kernelMaxSize - 1).overflow)
    #expect(dmapToPhys(VirtAddr(dmapBase - 1)) == nil)
    #expect(dmapToPhys(VirtAddr(dmapBase)) == PhysAddr(0))
    #expect(dmapToPhys(VirtAddr(dmapBase + dmapSize)) == nil)
    #expect(dmap(PhysAddr(dmapSize - 1)) == VirtAddr(dmapBase + dmapSize - 1))
}
