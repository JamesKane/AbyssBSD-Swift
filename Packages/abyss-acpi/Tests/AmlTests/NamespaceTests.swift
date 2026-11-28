// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust lib/aml (9a63d8e): lib/aml#1 has no #[test]s of its own; these
// pin the behaviour of the namespace and host types (cases derived from the Rust source).
import Alloc
import Fmt
import Shared
import Testing

@testable import Aml

private func nm(_ s: String) -> NameString { try! NameString.parse(s) }
private func seg(_ s: String) -> NameSeg { NameSeg(padded: s)! }

private func isDevice(_ ns: borrowing Namespace, _ id: NodeId) -> Bool {
    ns.withObject(id) { o in
        switch o {
        case .device: return true
        default: return false
        }
    } ?? false
}

private func ids(_ a: borrowing UniqueArray<NodeId>) -> [NodeId] {
    var out: [NodeId] = []
    var i = 0
    while i < a.count {
        out.append(a[i])
        i += 1
    }
    return out
}

extension AmlSuite {
@Test func regionSpaceReportsItsCaseName() {
    #expect(RegionSpace.systemMemory.reportedText == "SystemMemory")
    #expect(RegionSpace.pciBarTarget.reportedText == "PciBarTarget")
    #expect(RegionSpace.functionalFixedHw.reportedText == "FunctionalFixedHw")
    #expect(RegionSpace.oem(0x80).reportedText == "Oem(128)")
    #expect(RegionSpace.reserved(11).reportedText == "Reserved(11)")
}

@Test func rootIsLiveAndCannotBeRemoved() {
    var ns = Namespace()
    #expect(ns.count == 1)
    let rootLive = ns.contains(Namespace.root)
    #expect(rootLive)
    ns.remove(Namespace.root)
    let rootStill = ns.contains(Namespace.root)
    #expect(ns.count == 1 && rootStill)
    #expect(ns.parent(Namespace.root) == nil)
    #expect(ns.nodeName(Namespace.root) == NameSeg.root)
}

@Test func addResolveAndSearchRule() throws {
    var ns = Namespace()
    let sb = try ns.add(Namespace.root, seg("_SB"), .scope)
    let pci = try ns.add(sb, seg("PCI0"), .device)
    let sta = try ns.add(Namespace.root, seg("_STA"), .name(.integer(15)))
    #expect(ns.count == 4)
    #expect(ns.resolve(Namespace.root, nm("\\_SB.PCI0")) == pci)
    #expect(ns.resolve(sb, nm("PCI0")) == pci)
    // A bare segment searches upward: _STA is found from inside PCI0.
    #expect(ns.resolve(pci, nm("_STA")) == sta)
    // A prefixed form does not search.
    #expect(ns.resolve(pci, nm("^_STA")) == nil)
    #expect(ns.resolve(pci, nm("^^_STA")) == sta)
    #expect(ns.resolve(pci, nm("^^^_STA")) == nil)
    #expect(ns.resolve(sb, nm("^_SB.PCI0")) == pci)
    #expect(ns.resolve(sb, nm("PCI0.NOPE")) == nil)
    let pciIsDevice = isDevice(ns, pci)
    #expect(pciIsDevice)
    #expect(ns.path(pci).reportedText == "\\_SB_.PCI0")
    #expect(ns.path(Namespace.root).reportedText == "\\")
    #expect(ns.lookup(try AmlPath.parse("\\_SB.PCI0")) == pci)
    #expect(ns.lookup(try AmlPath.parse("\\_SB.NOPE")) == nil)
    #expect(ns.lookup(AmlPath()) == Namespace.root)
}

@Test func duplicateAndExternalPlaceholder() throws {
    var ns = Namespace()
    let a = try ns.add(Namespace.root, seg("FOO"), .device)
    #expect(throws: AmlError.alreadyExists) { try ns.add(Namespace.root, seg("FOO"), .scope) }
    let ext = try ns.add(Namespace.root, seg("BAR"), .external(8, 2))
    #expect(ns.withObject(ext) { $0.methodArgs } == 2)
    #expect(ns.withObject(ext) { $0.objectType } == .method)
    let def = try ns.add(Namespace.root, seg("BAR"), .device)
    let extIsDevice = isDevice(ns, ext)
    #expect(def == ext && extIsDevice)
    #expect(ns.withObject(a) { $0.methodArgs } == .some(nil))
    #expect(throws: AmlError.notFound) { try ns.add(NodeId(index: 99, generation: 0), seg("BAZ"), .scope) }
    #expect(ns.count == 3)
}

@Test func removeInvalidatesIdsAndReusesSlots() throws {
    var ns = Namespace()
    let a = try ns.add(Namespace.root, seg("AAAA"), .scope)
    let b = try ns.add(a, seg("BBBB"), .device)
    let c = try ns.add(b, seg("CCCC"), .device)
    let d = try ns.add(Namespace.root, seg("DDDD"), .scope)
    #expect(ns.count == 5)
    ns.remove(a)
    #expect(ns.count == 2)
    let live1 = [ns.contains(a), ns.contains(b), ns.contains(c), ns.contains(d)]
    #expect(live1 == [false, false, false, true])
    #expect(ns.childCount(Namespace.root) == 1)
    #expect(ns.child(Namespace.root, at: 0) == d)
    // The freed slots are reused with a new generation, so the old ids stay dead.
    let e = try ns.add(Namespace.root, seg("EEEE"), .scope)
    #expect(e != a && e != b && e != c)
    let live2 = [ns.contains(a), ns.contains(b), ns.contains(c), ns.contains(e)]
    #expect(live2 == [false, false, false, true])
    #expect(ns.nodeName(e) == seg("EEEE"))
    ns.remove(a)  // removing a dead id does nothing
    #expect(ns.count == 3)
}

@Test func walkAndChildrenKeepDefinitionOrder() throws {
    var ns = Namespace()
    let a = try ns.add(Namespace.root, seg("A"), .scope)
    let a1 = try ns.add(a, seg("A1"), .scope)
    let a2 = try ns.add(a, seg("A2"), .scope)
    let b = try ns.add(Namespace.root, seg("B"), .scope)
    let a11 = try ns.add(a1, seg("A11"), .scope)
    #expect(ids(ns.walk(Namespace.root)) == [Namespace.root, a, a1, a11, a2, b])
    #expect(ids(ns.walk(a)) == [a, a1, a11, a2])
    #expect(ns.withChildren(a) { $0.count } == 2)
    #expect(ns.withChildren(NodeId(index: 77, generation: 0)) { $0.count } == 0)
    #expect(ns.child(a, seg("A2")) == a2)
    #expect(ns.child(a, seg("B")) == nil)
    #expect(ns.child(a, at: 2) == nil && ns.child(a, at: -1) == nil)
}

@Test func aliasesAreFollowed() throws {
    var ns = Namespace()
    let target = try ns.add(Namespace.root, seg("TGT"), .device)
    let alias = try ns.add(Namespace.root, seg("ALS"), .alias(target))
    #expect(ns.follow(alias) == target)
    #expect(ns.resolve(Namespace.root, nm("ALS")) == target)
    #expect(ns.lookup(try AmlPath.parse("ALS")) == target)
    #expect(ns.withObject(alias) { $0.objectType } == .uninitialized)
    // A cycle is cut off by the chain limit.
    let x = try ns.add(Namespace.root, seg("XXXX"), .scope)
    let y = try ns.add(Namespace.root, seg("YYYY"), .alias(x))
    _ = ns.withObjectMut(x) { $0 = .alias(y) }
    #expect(ns.follow(x) == nil)
    // A dead target ends the chain.
    ns.remove(target)
    #expect(ns.follow(alias) == nil)
}

@Test func creationTarget() throws {
    var ns = Namespace()
    let sb = try ns.add(Namespace.root, seg("_SB"), .scope)
    let (p, last) = try ns.creationTarget(sb, nm("FOO"))
    #expect(p == sb && last == seg("FOO"))
    let (p2, l2) = try ns.creationTarget(sb, nm("\\_SB.BAZ"))
    #expect(p2 == sb && l2 == seg("BAZ"))
    #expect(throws: AmlError.notFound) { try ns.creationTarget(sb, nm("NOPE.FOO")) }
    #expect(throws: AmlError.invalidName) { try ns.creationTarget(sb, nm("\\")) }
    let (p3, l3) = try ns.creationTarget(sb, nm("^QUX"))
    #expect(p3 == Namespace.root && l3 == seg("QUX"))
}

@Test func objectMetadata() {
    let method = Method(data: SharedBytes(copying: [1, 2, 3, 4].span), start: 0, end: 4, args: 3, serialized: false, syncLevel: 0)
    #expect(Object.method(method.clone()).methodArgs == 3)
    #expect(Object.native(.osi, 1).methodArgs == 1)
    #expect(Object.external(8, 2).methodArgs == 2)
    #expect(Object.external(6, 2).methodArgs == nil)
    #expect(Object.external(6, 0).objectType == .device)
    #expect(Object.external(200, 0).objectType == .uninitialized)
    #expect(Object.name(.buffer(tryBytes([1]))).objectType == .buffer)
    #expect(Object.processor(id: 1, pblk: 2, pblkLen: 3).objectType == .processor)
    #expect(Object.powerResource(systemLevel: 1, resourceOrder: 2).clone().objectType == .powerResource)
    #expect(Object.region(Region(space: .systemIo, base: 1, len: 2, pci: nil)).objectType == .region)
    #expect(Object.mutex(MutexObj(syncLevel: 0, depth: 0, global: false)).objectType == .mutex)
    #expect(Object.event(0).objectType == .event && Object.thermalZone.objectType == .thermalZone)
    #expect(Object.bufferField(BufferField(source: .debug, bitOffset: 0, bitLen: 8)).clone().objectType == .bufferField)
    #expect(Object.name(.integer(5)).clone().objectType == .integer)
}

@Test func aTableBlobIsFreedWithItsLastNode() throws {
    let base = SharedDebug.live
    var ns = Namespace()
    let bytes = SharedBytes(copying: [1, 2, 3, 4].span)
    #expect(SharedDebug.live == base + 1)
    let a = try ns.add(Namespace.root, seg("MTHA"),
        .method(Method(data: bytes.clone(), start: 0, end: 4, args: 0, serialized: false, syncLevel: 0)))
    let b = try ns.add(Namespace.root, seg("MTHB"),
        .method(Method(data: bytes.clone(), start: 0, end: 4, args: 1, serialized: false, syncLevel: 0)))
    let f = try ns.add(Namespace.root, seg("FLDA"), .field(FieldUnit(
        kind: .region(a), bitOffset: 0, bitLen: 8, access: .byte, attrib: 0, accessLen: 0, lock: false,
        update: .preserve, connection: bytes.clone())))
    // The three nodes and `bytes` share one allocation.
    #expect(SharedDebug.live == base + 1)
    // A clone of an object is another handle on the same bytes.
    let copy = ns.withObject(a) { $0.clone() }!
    #expect(SharedDebug.live == base + 1)
    ns.remove(a)
    ns.remove(f)
    ns.remove(b)
    #expect(SharedDebug.live == base + 1)  // `bytes` and `copy` still hold it
    _ = consume copy
    #expect(SharedDebug.live == base + 1)
    _ = consume bytes
    #expect(SharedDebug.live == base)  // the last handle went with the last node
}

@Test func addThrowsNoMemoryLikeRust() throws {
    var ns = Namespace()
    defer { Heap.failAfter(nil) }
    // The root has no children yet, so the first add must allocate for them. As in Rust, the
    // slot is taken first, so the failed add leaves a stray slot behind (not counted, not a child).
    Heap.failAfter(0)
    #expect(throws: AmlError.noMemory) { try ns.add(Namespace.root, seg("AAAA"), .scope) }
    Heap.failAfter(nil)
    #expect(ns.count == 1 && ns.childCount(Namespace.root) == 0)
    #expect(ns.child(Namespace.root, seg("AAAA")) == nil)
    // The next add succeeds (negative control) and gets the index after the stray slot.
    let a = try ns.add(Namespace.root, seg("AAAA"), .scope)
    #expect(a.index == 2 && ns.count == 2 && ns.child(Namespace.root, seg("AAAA")) == a)
    // Exhaust the slots' capacity, then the slot array must grow and fail.
    var n = 0
    while true {
        Heap.failAfter(0)
        let name = seg("B" + String(n) + "BB")
        if (try? ns.add(Namespace.root, name, .scope)) == nil { break }
        n += 1
        if n > 64 { break }
    }
    Heap.failAfter(nil)
    // The slots reserve fails at n == 1 (root, stray slot, AAAA, B0BB are in), before the push,
    // so no stray slot is left and the next add gets index 4.
    #expect(n == 1)
    let before = ns.count
    let d = try ns.add(Namespace.root, seg("DDDD"), .scope)
    #expect(d.index == 4 && ns.count == before + 1 && ns.child(Namespace.root, seg("DDDD")) == d)
}

@Test func nodeMutationThroughClosures() throws {
    var ns = Namespace()
    let a = try ns.add(Namespace.root, seg("AAAA"), .name(.integer(1)))
    _ = ns.withObjectMut(a) { $0 = .name(.integer(2)) }
    #expect(ns.withObject(a) { $0.objectType } == .integer)
    #expect(ns.withNode(a) { $0.name } == seg("AAAA"))
    _ = ns.withNodeMut(a) { $0.name = seg("BBBB") }
    #expect(ns.nodeName(a) == seg("BBBB"))
    #expect(ns.withNode(NodeId(index: 5, generation: 5)) { $0.name } == nil)
    #expect(NodeId(index: 1, generation: 0) < NodeId(index: 1, generation: 1))
    #expect(NodeId(index: 1, generation: 9) < NodeId(index: 2, generation: 0))
}

// MARK: host

@Test func regionSpaceBytesRoundTrip() {
    for v in 0...255 {
        let b = UInt8(v)
        #expect(RegionSpace(byte: b).byte == b)
    }
    #expect(RegionSpace(byte: 0) == .systemMemory && RegionSpace(byte: 0x0a) == .pcc)
    #expect(RegionSpace(byte: 0x7f) == .functionalFixedHw)
    #expect(RegionSpace(byte: 0x80) == .oem(0x80) && RegionSpace(byte: 0xff) == .oem(0xff))
    #expect(RegionSpace(byte: 0x0b) == .reserved(0x0b) && RegionSpace(byte: 0x7e) == .reserved(0x7e))
    #expect(RegionSpace.smBus.isBufferProtocol && RegionSpace.ipmi.isBufferProtocol)
    #expect(RegionSpace.genericSerialBus.isBufferProtocol)
    #expect(!RegionSpace.generalPurposeIo.isBufferProtocol && !RegionSpace.systemMemory.isBufferProtocol)
}

@Test func regionSpaceOrderIsDeclarationOrder() {
    #expect(RegionSpace.systemMemory < .systemIo)
    #expect(RegionSpace.functionalFixedHw < .oem(0))
    #expect(RegionSpace.oem(0xff) < .reserved(0))
    #expect(RegionSpace.oem(1) < .oem(2))
    #expect(!(RegionSpace.oem(2) < .oem(2)))
    #expect(RegionSpace.reserved(3) < .reserved(4))
}

@Test func accessWidthAndAddress() {
    #expect(AccessWidth.u8.bytes == 1 && AccessWidth.u64.bytes == 8)
    #expect(AccessWidth.u16.bits == 16 && AccessWidth.u32.bits == 32)
    #expect(AccessWidth.u8 < .u16 && AccessWidth.u32 < .u64)
    let a = RegionAccess(space: .systemMemory, region: Namespace.root, base: UInt64.max, offset: 2,
                         width: .u8, pci: nil)
    #expect(a.address == 1)
    #expect(PciAddress(segment: 0, bus: 1, device: 0, function: 0) < PciAddress(segment: 0, bus: 1, device: 0, function: 1))
    #expect(PciAddress(segment: 1, bus: 0, device: 0, function: 0) > PciAddress(segment: 0, bus: 255, device: 31, function: 7))
    #expect(Attrib.quick == 0x02 && Attrib.rawProcessBytes == 0x0f && Attrib.block == 0x0a)
}

private struct DefaultHost: Host {
    mutating func read(_ access: RegionAccess) throws(HostError) -> UInt64 { 7 }
    mutating func write(_ access: RegionAccess, _ value: UInt64) throws(HostError) {}
}

@Test func hostDefaultsAreSafe() {
    var h = DefaultHost()
    let access = RegionAccess(space: .systemIo, region: Namespace.root, base: 0, offset: 0, width: .u8, pci: nil)
    #expect((try? h.read(access)) == 7)
    #expect(throws: HostError.unsupported) {
        let t = BufferTransfer(space: .smBus, region: Namespace.root, command: 0, attrib: Attrib.byte,
                               accessLen: 0, connection: nil, write: nil, handler: nil)
        _ = try h.transfer(t)
    }
    let conn: [UInt8] = [1, 2]
    #expect(throws: HostError.unsupported) {
        let g = GpioAccess(region: Namespace.root, connection: conn.span, pin: 0, count: 1, handler: nil)
        _ = try h.gpioRead(g)
    }
    #expect(throws: HostError.unsupported) {
        let g = GpioAccess(region: Namespace.root, connection: conn.span, pin: 0, count: 1, handler: nil)
        try h.gpioWrite(g, 1)
    }
    h.sleep(1)
    h.stall(1)
    h.notify(Namespace.root, 0x80)
    h.releaseGlobalLock()
    h.fatal(kind: 1, code: 2, arg: 3)
    h.debug(.integer(1))
    let t = h.timer()
    #expect(t == 0)
    let locked = h.acquireGlobalLock(timeoutMs: 0xFFFF)
    #expect(locked)
    let sig: [UInt8] = Array("SSDT".utf8)
    let table = h.dataTable(signature: sig.span, oemId: sig.span, oemTableId: sig.span)
    #expect(table == nil)
    #expect(HostError.failed.reportedText == "Failed")
}
}
