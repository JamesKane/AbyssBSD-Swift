// SPDX-License-Identifier: BSD-2-Clause
// Tests for lib/acpi-tables#1 (9a63d8e). The Rust crate's #[test]s live in
// src/tests*.rs and arrive with slices #3 and #4; these cover the code of this slice.
import Testing

@testable import AcpiTables

typealias ImageMem = SpanMemory

/// The error `body` throws, if any (`#expect(throws:)` cannot take `~Escapable` results).
func thrown(_ body: () throws -> Void) -> AcpiError? {
    do {
        try body()
        return nil
    } catch {
        return error as? AcpiError
    }
}

func expectNone<T: ~Escapable>(
    _ x: borrowing T?, sourceLocation: SourceLocation = #_sourceLocation
) {
    if x != nil {
        Issue.record("expected nil", sourceLocation: sourceLocation)
    }
}

func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8)] }
func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> UInt32($0 * 8)) } }
func le64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: v >> UInt64($0 * 8)) } }

/// A table of `sig` with `revision` and `body`, checksummed.
func table(_ sig: String, revision: UInt8 = 1, body: [UInt8]) -> [UInt8] {
    var t = Array(sig.utf8) + le32(UInt32(36 + body.count)) + [revision, 0]
    t += Array("ABYSS ".utf8) + Array("TESTTBL ".utf8) + le32(7) + Array("CRTR".utf8) + le32(1)
    t += body
    t[9] = 0 &- t.reduce(0, &+)
    return t
}

/// A GAS: space, width, offset, access size, address.
func gas(_ space: UInt8, _ width: UInt8, _ access: UInt8, _ address: UInt64) -> [UInt8] {
    [space, width, 0, access] + le64(address)
}

@Test func sdtReadChecksAndAccessors() throws {
    let t = table("HPET", revision: 3, body: [1, 2, 3, 4])
    let mem = ImageMem(t.span, base: 0x1000)
    let sdt = try Sdt.read(mem, at: 0x1000)
    #expect(sdt.phys == 0x1000)
    #expect(sdt.signature == .hpet)
    #expect(sdt.revision == 3)
    #expect(sdt.oemRevision == 7)
    #expect(sdt.oemId.count == 6 && sdt.oemId[0] == UInt8(ascii: "A"))
    #expect(sdt.oemTableId.count == 8)
    #expect(sdt.body.count == 4 && sdt.body[3] == 4)
    #expect(sdt.bytes.count == 40)
}

@Test func sdtReadRejectsBadTables() {
    var t = table("HPET", body: [1, 2, 3, 4])
    t[40 - 1] ^= 1
    #expect(thrown { _ = try Sdt.read(ImageMem(t.span), at: 0) } == AcpiError.badChecksum(.hpet))
    #expect(thrown { _ = try Sdt.read(ImageMem(t.span), at: 0x8000) } == AcpiError.unreachable(0x8000))

    var short = table("HPET", body: [])
    short.replaceSubrange(4..<8, with: le32(35))
    #expect(thrown { _ = try Sdt.read(ImageMem(short.span), at: 0) } == AcpiError.badLength(.hpet))

    var long = table("HPET", body: [])
    long.replaceSubrange(4..<8, with: le32(0x100))
    #expect(thrown { _ = try Sdt.read(ImageMem(long.span), at: 0) } == AcpiError.unreachable(0))
}

/// An RSDP at 0, an XSDT at 0x100 listing the given tables, which are placed from 0x200.
func image(rsdpRevision: UInt8 = 2, xsdtSig: String = "XSDT", tables: [[UInt8]]) -> [UInt8] {
    var img = [UInt8](repeating: 0, count: 0x200)
    var addrs: [UInt64] = []
    for t in tables {
        addrs.append(UInt64(img.count))
        img += t
    }
    let xsdt = table(xsdtSig, body: addrs.flatMap(le64))
    img.replaceSubrange(0x100..<0x100 + xsdt.count, with: xsdt)
    var rsdp = Array("RSD PTR ".utf8) + [0] + Array("OEMID!".utf8) + [rsdpRevision] + le32(0)
    rsdp += le32(36) + le64(0x100) + [0, 0, 0, 0]
    rsdp[8] = 0 &- rsdp[0..<20].reduce(0, &+)
    rsdp[32] = 0 &- rsdp.reduce(0, &+)
    img.replaceSubrange(0..<36, with: rsdp)
    return img
}

@Test func tablesFindAndIterate() throws {
    let hpet = table("HPET", body: [UInt8](repeating: 0, count: 20))
    var bad = table("FACP", body: [0, 0])
    bad[9] ^= 0xff
    let img = image(tables: [bad, hpet])
    let tables = try Tables(mem: ImageMem(img.span), rsdp: 0)
    #expect(tables.oemId[0] == UInt8(ascii: "O") && tables.oemId[5] == UInt8(ascii: "!"))
    #expect(tables.xsdt.signature == .xsdt)

    var addrs = tables.addresses()
    #expect(addrs.next() == UInt64(0x200))
    #expect(addrs.next() == UInt64(0x200 + bad.count))
    #expect(addrs.next() == nil)

    var walk = tables.iter()
    #expect(thrown { _ = try walk.next() } == AcpiError.badChecksum(.facp))
    let second = try walk.next()
    let secondSignature = second?.signature
    #expect(secondSignature == .hpet)
    expectNone(try walk.next())

    let found = tables.find(.hpet)
    let foundPhys = found?.phys
    #expect(foundPhys == UInt64(0x200 + bad.count))
    let missing = tables.find(.facp)
    expectNone(missing)
    let readBack = try tables.read(UInt64(0x200 + bad.count))
    #expect(readBack.signature == .hpet)
}

@Test func tablesRejectBadRoots() throws {
    let ok = image(tables: [])
    #expect(thrown { _ = try Tables(mem: ImageMem(ok.span), rsdp: 0x4000) } == AcpiError.unreachable(0x4000))

    var noMagic = ok
    noMagic[0] = 0
    #expect(thrown { _ = try Tables(mem: ImageMem(noMagic.span), rsdp: 0) } == AcpiError.badSignature)

    var sum = ok
    // The magic still checks, then the v1 checksum fails.
    sum[9] ^= 1
    #expect(thrown { _ = try Tables(mem: ImageMem(sum.span), rsdp: 0) } == AcpiError.badChecksum(.rsd))

    // ACPI 1.0: revision byte 0, with the v1 checksum fixed up.
    var v1 = ok
    v1[15] = 0
    v1[8] = 0
    v1[8] = 0 &- v1[0..<20].reduce(0, &+)
    #expect(thrown { _ = try Tables(mem: ImageMem(v1.span), rsdp: 0) } == AcpiError.acpi1)

    let notXsdt = image(xsdtSig: "RSDT", tables: [])
    #expect(thrown { _ = try Tables(mem: ImageMem(notXsdt.span), rsdp: 0) } == AcpiError.badSignature)

    let odd = image(tables: [])
    var oddBody = odd
    let xsdt = table("XSDT", body: [1, 2, 3])
    oddBody.replaceSubrange(0x100..<0x100 + xsdt.count, with: xsdt)
    #expect(thrown { _ = try Tables(mem: ImageMem(oddBody.span), rsdp: 0) } == AcpiError.badLength(.xsdt))
}

@Test func gasParseAndAccessBytes() throws {
    let b = [0xff] + gas(1, 8, 0, 0x3f8)
    let g = try Gas(parsing: b.span, at: 1)
    #expect(g == Gas(space: .io, bitWidth: 8, bitOffset: 0, accessSize: 0, address: 0x3f8))
    #expect(g.accessBytes == 1)
    #expect(thrown { _ = try Gas(parsing: b.span, at: 2) } == AcpiError.malformed(.gasOutOfBounds))
    #expect(try Gas(parsing: gas(2, 0, 0, 0).span, at: 0).space == .pciConfig)
    #expect(try Gas(parsing: gas(0, 0, 0, 0).span, at: 0).space == .memory)
    #expect(try Gas(parsing: gas(7, 0, 0, 0).span, at: 0).space == .other(7))
    for (access, width, want): (UInt8, UInt8, UInt8?) in
        [(1, 0, 1), (2, 0, 2), (3, 0, 4), (4, 0, 8), (0, 16, 2), (0, 32, 4), (0, 64, 8), (0, 12, nil)]
    {
        let g = Gas(space: .memory, bitWidth: width, bitOffset: 0, accessSize: access, address: 1)
        #expect(g.accessBytes == want)
    }
}

@Test func hpetParse() throws {
    let body = le32(0x8086_a701) + gas(0, 64, 0, 0xfed0_0000) + [3] + le16(0x80) + [0x21]
    let t = table("HPET", body: body)
    let sdt = Sdt(phys: 0, bytes: t.span)
    let h = try Hpet(parsing: sdt)
    #expect(h.base.address == 0xfed0_0000)
    #expect(h.number == 3 && h.minTick == 0x80)
    #expect(h.blockId.hardwareRevision == 0x01)
    #expect(h.blockId.comparators == 8)
    #expect(h.blockId.counter64Bit && h.blockId.legacyReplacement)
    #expect(h.blockId.vendorId == 0x8086)
    #expect(h.pageProtection.protectedBytes == 4096)
    #expect(h.pageProtection.oemAttributes == 2)
    #expect(PageProtection(rawValue: 2).protectedBytes == 65_536)
    #expect(PageProtection(rawValue: 0).protectedBytes == nil)

    let short = table("HPET", body: Array(body[0..<10]))
    #expect(thrown { _ = try Hpet(parsing: Sdt(phys: 0, bytes: short.span)) } == AcpiError.badLength(.hpet))
    #expect(thrown { _ = try Hpet(parsing: Sdt(phys: 0, bytes: table("FACP", body: []).span)) } == AcpiError.badSignature)
}

@Test func fadtFields() throws {
    var body = [UInt8](repeating: 0, count: 276 - 36)
    func put(_ off: Int, _ bytes: [UInt8]) { body.replaceSubrange(off - 36..<off - 36 + bytes.count, with: bytes) }
    put(36, le32(0x1000))  // FIRMWARE_CTRL
    put(40, le32(0x2000))  // DSDT
    put(132, le64(0x9000))  // X_FIRMWARE_CTRL wins
    put(45, [4])
    put(46, le16(9))
    put(48, le32(0xb2))
    put(52, [0xa0, 0xa1])
    put(56, le32(0x600))  // PM1a event, legacy
    put(88, [4])
    put(76, le32(0x608))  // PM timer, legacy
    put(91, [4])
    put(148 + 0, gas(0, 32, 0, 0xdead_0000))  // X_PM1A_EVT_BLK
    put(108, [0x32])
    put(112, le32(1 << 8 | 1 << 10))  // TMR_VAL_EXT, RESET_REG_SUP
    put(116, gas(1, 8, 1, 0xcf9))
    put(128, [6])
    put(109, le16(0x3))
    put(129, le16(0x1))
    put(131, [0x12])
    put(268, le64(0x1234))
    let t = table("FACP", revision: 6, body: body)
    let f = try Fadt(parsing: Sdt(phys: 0, bytes: t.span))
    #expect(f.majorVersion == 6 && f.minorVersion == 2)
    #expect(f.facs == 0x9000 && f.dsdt == 0x2000)
    #expect(f.preferredPmProfile == 4 && f.sciInterrupt == 9 && f.smiCommandPort == 0xb2)
    #expect(f.acpiEnableDisable?.enable == 0xa0 && f.acpiEnableDisable?.disable == 0xa1)
    #expect(f.pm1aEventBlock?.address == 0xdead_0000)
    #expect(f.pm1bEventBlock == nil)
    let pm = f.pmTimer
    let timer = try #require(pm)
    #expect(timer.bits == 32)
    #expect(timer.block == Gas(space: .io, bitWidth: 32, bitOffset: 0, accessSize: 0, address: 0x608))
    #expect(f.pm1EventLength == 4 && f.century == 0x32)
    #expect(f.iapcBootArch?.legacyDevices == true && f.iapcBootArch?.has8042 == true)
    #expect(f.iapcBootArch?.vgaNotPresent == false)
    #expect(f.armBootArch?.psciCompliant == true && f.armBootArch?.psciUseHvc == false)
    let rr = f.resetRegister
    let reset = try #require(rr)
    #expect(reset.value == 6 && reset.register.address == 0xcf9)
    #expect(f.hypervisorVendor == 0x1234)
    #expect(f.sleepControlRegister == nil)

    // An older, shorter table: revision 4 has no minor version, fields past the end are nil.
    let old = table("FACP", revision: 4, body: Array(body[0..<(120 - 36)]))
    let o = try Fadt(parsing: Sdt(phys: 0, bytes: old.span))
    #expect(o.minorVersion == nil)
    #expect(o.hypervisorVendor == nil && o.armBootArch == nil && o.dsdt == 0x2000)
    #expect(o.flags?.rawValue == 1 << 8 | 1 << 10)
    #expect(o.resetRegister == nil)
    #expect(thrown { _ = try Fadt(parsing: Sdt(phys: 0, bytes: table("HPET", body: []).span)) } == AcpiError.badSignature)
}

@Test func fadtFlagBits() {
    for bit in UInt32(0)..<22 {
        let f = FadtFlags(rawValue: 1 << bit)
        let set = [
            f.wbinvd, f.wbinvdFlush, f.procC1, f.pLvl2Up, f.pwrButton, f.slpButton, f.fixRtc,
            f.rtcS4, f.tmrValExt, f.dckCap, f.resetRegSup, f.sealedCase, f.headless, f.cpuSwSlp,
            f.pciExpWak, f.usePlatformClock, f.s4RtcStsValid, f.remotePowerOnCapable,
            f.forceApicClusterModel, f.forceApicPhysicalDestinationMode, f.hwReducedAcpi,
            f.lowPowerS0IdleCapable,
        ]
        #expect(set.filter { $0 }.count == 1 && set[Int(bit)])
    }
    #expect(FadtFlags(rawValue: 2 << 22).persistentCpuCaches == 2)
    #expect(FadtFlags(rawValue: 3 << 22).persistentCpuCaches == 3)
}

@Test func csrtGroupsAndDma() throws {
    var shared = [UInt8](repeating: 0, count: 28)
    shared.replaceSubrange(4..<8, with: le32(0x1000_0000))
    shared.replaceSubrange(8..<12, with: le32(0x2))
    shared.replaceSubrange(12..<16, with: le32(77))
    shared[18] = 8
    shared[19] = 40
    shared.replaceSubrange(20..<22, with: le16(16))
    shared.replaceSubrange(22..<24, with: le16(4))
    let resource = le32(16) + le16(3) + le16(1) + le32(0xaa) + [1, 2, 3, 4]
    let groupLen = 24 + shared.count + resource.count
    let group =
        le32(UInt32(groupLen)) + Array("CIX ".utf8) + le32(0) + le16(5) + le16(6) + le16(7)
        + le16(0) + le32(UInt32(shared.count)) + shared + resource
    let t = table("CSRT", body: group)
    let csrt = try Csrt(parsing: Sdt(phys: 0, bytes: t.span))
    var groups = csrt.groups()
    guard let g = try groups.next() else {
        Issue.record("no group")
        return
    }
    #expect(g.vendor == 0x2058_4943 && g.device == 5 && g.subdevice == 6 && g.revision == 7)
    let dmaOpt = g.dmaController
    let dma = try #require(dmaOpt)
    #expect(dma.mmioBase == 0x2_1000_0000 && dma.gsi == 77 && dma.channels == 8)
    #expect(dma.addressWidth == 40 && dma.baseRequestLine == 16 && dma.requestLines == 4)
    #expect(dma.serves(16) && dma.serves(19) && !dma.serves(20) && !dma.serves(15))
    var rs = g.resources()
    guard let r = try rs.next() else {
        Issue.record("no resource")
        return
    }
    #expect(r.kind == 3 && r.subtype == 1 && r.uid == 0xaa && r.data.count == 4)
    expectNone(try rs.next())
    expectNone(try groups.next())

    // A group that runs past the table throws once, then the list is over.
    let truncated = table("CSRT", body: Array(group[0..<30]))
    var bad = try Csrt(parsing: Sdt(phys: 0, bytes: truncated.span)).groups()
    #expect(thrown { _ = try bad.next() } == AcpiError.malformed(.csrtResourceGroup))
    expectNone(try bad.next())

    // A resource shorter than its header throws.
    var shortRes = group
    shortRes.replaceSubrange(24 + 28..<24 + 28 + 4, with: le32(8))
    let shortSdt = Sdt(phys: 0, bytes: table("CSRT", body: shortRes).span)
    var shortGroups = try Csrt(parsing: shortSdt).groups()
    guard let sg = try shortGroups.next() else {
        Issue.record("no group")
        return
    }
    var rs2 = sg.resources()
    #expect(thrown { _ = try rs2.next() } == AcpiError.malformed(.csrtResourceDescriptor))
    expectNone(try rs2.next())
}

@Test func dbg2SerialPorts() throws {
    func device(type: UInt16, subtype: UInt16, address: UInt64, gasCount: UInt8 = 1) -> [UInt8] {
        var d = [UInt8](repeating: 0, count: 22 + 12 + 4)
        d[0] = 0
        d.replaceSubrange(1..<3, with: le16(UInt16(d.count)))
        d[3] = gasCount
        d.replaceSubrange(12..<14, with: le16(type))
        d.replaceSubrange(14..<16, with: le16(subtype))
        d.replaceSubrange(18..<20, with: le16(22))
        d.replaceSubrange(22..<34, with: gas(0, 32, 3, address))
        return d
    }
    let devices = [
        device(type: 0x8001, subtype: 0, address: 0x1),
        device(type: 0x8000, subtype: 0x0003, address: 0x9000_0000),
        device(type: 0x8000, subtype: 0x0000, address: 0x3f8, gasCount: 0),
        device(type: 0x8000, subtype: 0x4242, address: 0x2000),
    ]
    let body = le32(44) + le32(4) + devices.flatMap { $0 }
    let t = table("DBG2", body: body)
    var ports = serialPorts(Sdt(phys: 0, bytes: t.span))
    guard let a = try ports.next() else {
        Issue.record("no port")
        return
    }
    #expect(a.kind == .pl011 && a.base.address == 0x9000_0000)
    guard let b = try ports.next() else {
        Issue.record("no port")
        return
    }
    #expect(b.kind == .other(0x4242) && b.base.address == 0x2000)
    expectNone(try ports.next())

    // A device whose length is under the minimum throws once.
    var broken = body
    broken[8 + 1] = 5
    var bad = serialPorts(Sdt(phys: 0, bytes: table("DBG2", body: broken).span))
    #expect(thrown { _ = try bad.next() } == AcpiError.malformed(.dbg2DeviceEntry))
    expectNone(try bad.next())

    var wrong = serialPorts(Sdt(phys: 0, bytes: table("HPET", body: body).span))
    #expect(thrown { _ = try wrong.next() } == AcpiError.badSignature)
    expectNone(try wrong.next())
    var none = serialPorts(Sdt(phys: 0, bytes: table("DBG2", body: []).span))
    #expect(thrown { _ = try none.next() } == AcpiError.badLength(.dbg2))
}

@Test func uartKindSubtypes() {
    for s: UInt16 in [0, 1, 5, 0x12] { #expect(UartKind(subtype: s) == .ns16550) }
    #expect(UartKind(subtype: 3) == .pl011)
    #expect(UartKind(subtype: 0xd) == .sbsaGeneric && UartKind(subtype: 0xe) == .sbsaGeneric)
    #expect(UartKind(subtype: 2) == .other(2))
}

@Test func gtdtTimersAndPlatformTimers() throws {
    var body = [UInt8](repeating: 0, count: 104 - 36)
    func put(_ off: Int, _ bytes: [UInt8]) { body.replaceSubrange(off - 36..<off - 36 + bytes.count, with: bytes) }
    put(36, le64(0xffff_ffff_ffff_ffff))  // CNTControlBase: not provided
    put(48, le32(29) + le32(5))  // secure EL1, with always-on
    put(56, le32(30) + le32(0))
    put(80, le64(0x4000))
    put(88, le32(2))  // two platform timers
    put(92, le32(104))
    put(96, le32(0))  // virtual EL2 absent: GSIV 0
    // A GT block with two frames, and a watchdog.
    var frames: [UInt8] = []
    for n in 0..<2 {
        var f = [UInt8](repeating: 0, count: 40)
        f[0] = UInt8(n)
        f.replaceSubrange(4..<12, with: le64(0x1000 * UInt64(n + 1)))
        f.replaceSubrange(12..<20, with: le64(UInt64.max))
        f.replaceSubrange(20..<24, with: le32(UInt32(40 + n)))
        f.replaceSubrange(24..<28, with: le32(3))
        f.replaceSubrange(36..<40, with: le32(2))
        frames += f
    }
    let blockLen = 20 + frames.count
    let block = [0] + le16(UInt16(blockLen)) + [0] + le64(0x5000) + le32(2) + le32(20) + frames
    let wd = [1] + le16(28) + [0] + le64(0x6000) + le64(0x7000) + le32(48) + le32(5)
    let t = table("GTDT", revision: 3, body: body + block + wd)
    let g = try Gtdt(parsing: Sdt(phys: 0, bytes: t.span))
    #expect(g.cntControlBase == nil && g.cntReadBase == 0x4000)
    let el1Opt = g.secureEl1
    let el1 = try #require(el1Opt)
    #expect(el1.gsiv == 29 && el1.flags.edgeTriggered && !el1.flags.activeLow && el1.flags.alwaysOn)
    #expect(g.nonsecureEl1?.gsiv == 30 && g.virtualEl1 == nil && g.nonsecureEl2 == nil)
    #expect(g.virtualEl2 == nil)

    var pt = g.platformTimers()
    guard let t1 = try pt.next(), case .gtBlock(let b) = t1 else {
        Issue.record("expected a GT block")
        return
    }
    #expect(b.cntCtlBase == 0x5000)
    var fs = b.frames()
    guard let f0 = fs.next() else {
        Issue.record("no frame")
        return
    }
    #expect(f0.frameNumber == 0 && f0.cntBase == 0x1000 && f0.cntEl0Base == .max)
    #expect(f0.physicalGsiv == 40 && f0.physicalFlags.edgeTriggered && f0.physicalFlags.activeLow)
    #expect(!f0.secure && f0.alwaysOn)
    #expect(fs.next()?.frameNumber == 1)
    #expect(fs.next() == nil)
    guard let t2 = try pt.next(), case .watchdog(let w) = t2 else {
        Issue.record("expected a watchdog")
        return
    }
    #expect(w.refreshFrame == 0x6000 && w.controlFrame == 0x7000 && w.gsiv == 48)
    #expect(w.edgeTriggered && !w.activeLow && w.secure)
    expectNone(try pt.next())

    // A zero-length structure ends the walk with one error instead of looping.
    let zero = table("GTDT", revision: 3, body: body + [0, 0, 0, 0])
    var zt = try Gtdt(parsing: Sdt(phys: 0, bytes: zero.span)).platformTimers()
    #expect(thrown { _ = try zt.next() } == AcpiError.malformed(.gtdtPlatformTimerLength))
    expectNone(try zt.next())

    // Too short to hold even the ACPI 5.0 layout.
    let tiny = table("GTDT", body: [UInt8](repeating: 0, count: 10))
    #expect(thrown { _ = try Gtdt(parsing: Sdt(phys: 0, bytes: tiny.span)) } == AcpiError.badLength(.gtdt))
}

@Test func gtdtVirtualEl2NeedsRevision3AndNoOverlap() throws {
    var body = [UInt8](repeating: 0, count: 104 - 36)
    func put(_ off: Int, _ bytes: [UInt8]) { body.replaceSubrange(off - 36..<off - 36 + bytes.count, with: bytes) }
    put(96, le32(28) + le32(1))
    let r3 = try Gtdt(parsing: Sdt(phys: 0, bytes: table("GTDT", revision: 3, body: body).span))
    #expect(r3.virtualEl2?.gsiv == 28)
    let r2 = try Gtdt(parsing: Sdt(phys: 0, bytes: table("GTDT", revision: 2, body: body).span))
    #expect(r2.virtualEl2 == nil)
    put(88, le32(1))
    put(92, le32(96))  // a platform timer where the EL2 field would be
    let overlap = try Gtdt(parsing: Sdt(phys: 0, bytes: table("GTDT", revision: 3, body: body).span))
    #expect(overlap.virtualEl2 == nil)
}

@Test func firmwareAddressNearIntMaxIsUnreachable() throws {
    let img = image(tables: [table("HPET", body: [UInt8](repeating: 0, count: 20))])
    let tables = try Tables(mem: ImageMem(img.span), rsdp: 0)
    let wild: UInt64 = 0x7fff_ffff_ffff_fff0
    #expect(thrown { _ = try tables.read(wild) } == AcpiError.unreachable(wild))
    #expect(thrown { _ = try Sdt.read(ImageMem(img.span), at: wild) } == AcpiError.unreachable(wild))
    // An XSDT entry that wild is one `unreachable` item, and the walk goes on.
    var patched = img
    patched.replaceSubrange(0x100 + 36..<0x100 + 44, with: le64(wild))
    let sum = patched[0x100..<0x100 + 44].reduce(0, &+)
    patched[0x100 + 9] = patched[0x100 + 9] &- sum
    let t2 = try Tables(mem: ImageMem(patched.span), rsdp: 0)
    var walk = t2.iter()
    #expect(thrown { _ = try walk.next() } == AcpiError.unreachable(wild))
}

@Test func errorReports() {
    #expect(AcpiError.unreachable(4096).reportedText == "Unreachable(4096)")
    #expect(AcpiError.badSignature.reportedText == "BadSignature")
    #expect(AcpiError.badChecksum(.hpet).reportedText == "BadChecksum([72, 80, 69, 84])")
    #expect(AcpiError.badLength(.xsdt).reportedText == "BadLength([88, 83, 68, 84])")
    #expect(AcpiError.acpi1.reportedText == "Acpi1")
    #expect(AcpiError.malformed(.gasOutOfBounds).reportedText == "Malformed(\"GAS out of bounds\")")
    #expect(Signature.rsd.reportedText == "[82, 83, 68, 32]")
    #expect(Malformed.csrtResourceGroup.reportedText == "\"CSRT resource group\"")
}

@Test func uartKindAndAddressSpaceReports() {
    #expect(UartKind.ns16550.reportedText == "Ns16550")
    #expect(UartKind.pl011.reportedText == "Pl011")
    #expect(UartKind.sbsaGeneric.reportedText == "SbsaGeneric")
    #expect(UartKind.other(7).reportedText == "Other(7)")
    #expect(AddressSpace.memory.reportedText == "Memory")
    #expect(AddressSpace.io.reportedText == "Io")
    #expect(AddressSpace.pciConfig.reportedText == "PciConfig")
    #expect(AddressSpace.other(7).reportedText == "Other(7)")
}

@Test func tableViewsCompareByContent() throws {
    let fa = table("FACP", body: [UInt8](repeating: 1, count: 20))
    let fb = table("FACP", body: [UInt8](repeating: 2, count: 20))
    let ia = ImageMem(fa.span), ib = ImageMem(fb.span)
    let f1 = try Fadt(parsing: try Sdt.read(ia, at: 0))
    let f2 = try Fadt(parsing: try Sdt.read(ia, at: 0))
    let f3 = try Fadt(parsing: try Sdt.read(ib, at: 0))
    let samef = f1 == f2, difff = f1 != f3
    #expect(samef && difff)

    let ca = table("CSRT", body: [])
    let cb = table("CSRT", body: [0, 0, 0, 0])
    let c1 = try Csrt(parsing: try Sdt.read(ImageMem(ca.span), at: 0))
    let c2 = try Csrt(parsing: try Sdt.read(ImageMem(ca.span), at: 0))
    let c3 = try Csrt(parsing: try Sdt.read(ImageMem(cb.span), at: 0))
    let samec = c1 == c2, diffc = c1 != c3
    #expect(samec && diffc)

    let ga = table("GTDT", revision: 2, body: [UInt8](repeating: 0, count: 44))
    let gb = table("GTDT", revision: 3, body: [UInt8](repeating: 0, count: 44))
    let g1 = try Gtdt(parsing: try Sdt.read(ImageMem(ga.span), at: 0))
    let g2 = try Gtdt(parsing: try Sdt.read(ImageMem(ga.span), at: 0))
    let g3 = try Gtdt(parsing: try Sdt.read(ImageMem(gb.span), at: 0))
    let sameg = g1 == g2, diffg = g1 != g3
    #expect(sameg && diffg)
}

@Test func publicInitialisers() {
    let flags = GtFrameFlags(rawValue: 3)
    let frame = GtFrame(
        frameNumber: 1, cntBase: 2, cntEl0Base: 3, physicalGsiv: 4, physicalFlags: flags,
        virtualGsiv: 5, virtualFlags: flags, secure: false, alwaysOn: true)
    #expect(frame.cntBase == 2 && frame.alwaysOn)
    let dog = Watchdog(
        refreshFrame: 1, controlFrame: 2, gsiv: 3, edgeTriggered: true, activeLow: false, secure: false)
    #expect(dog.gsiv == 3 && dog.edgeTriggered)
    let g = Gas(space: .memory, bitWidth: 32, bitOffset: 0, accessSize: 3, address: 0xfed0_0000)
    let h = Hpet(
        blockId: HpetBlockId(rawValue: 0), base: g, number: 0, minTick: 0x80,
        pageProtection: PageProtection(rawValue: 0))
    #expect(h.minTick == 0x80)
}
