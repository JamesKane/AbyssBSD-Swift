// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust boot/bootproto (9a63d8e).
import BootProto
import Fmt
import Testing

private func validation(_ h: Header) -> HandoffError? {
    do throws(HandoffError) {
        try h.validate()
        return nil
    } catch {
        return error
    }
}

@Test func headerValidation() {
    #expect(validation(Header.current) == nil)
    var h = Header.current
    h.version = handoffVersion + 1
    #expect(validation(h) == .unsupportedVersion(handoffVersion + 1))
    h = Header.current
    h.size += 8
    if case .sizeMismatch? = validation(h) {} else { Issue.record("expected sizeMismatch") }
    h.magic = 0
    #expect(validation(h) == .badMagic(0))
}

@Test func optRoundTrips() {
    let o: Opt<PhysAddr> = Opt(PhysAddr(0x1000))
    #expect(o.get() == PhysAddr(0x1000))
    #expect(Opt<UInt64>.none.get() == nil)
}

@Test func regionRange() {
    let r = MemoryRegion(
        start: PhysAddr(0x10_0000), pages: 16, kind: .free, reserved: 0, firmwareAttributes: 0)
    #expect(r.range.end == PhysAddr(0x11_0000))
    #expect(MemoryKind.acpiNvs.isRam)
    #expect(!MemoryKind.mmio.isRam)
}

// Not in the Rust tests: the assertion of its `const _` block, the magic's bytes, and the
// debug reports.
@Test func constantsAndInvariants() {
    #expect(MemoryLayout<BootInfo>.size < 1 << 16)
    var le: UInt64 = 0
    for (i, b) in "ABYSSBI".utf8.enumerated() { le |= UInt64(b) << UInt64(8 * i) }
    #expect(handoffMagic == le)
    #expect(Table<UInt8>.empty.len == 0)
    #expect(Table<UInt8>.empty.base == .zero)
    #expect(MemoryKind.persistent.rawValue == 12)
    #expect(EntropySource.timer.rawValue == 3)
}

@Test func debugReports() {
    #expect(HandoffError.badMagic(0).debugReportedText == "BadMagic(0)")
    #expect(
        HandoffError.sizeMismatch(expected: 1, found: 2).debugReportedText
            == "SizeMismatch { expected: 1, found: 2 }")
}
