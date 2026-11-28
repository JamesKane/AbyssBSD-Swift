// SPDX-License-Identifier: BSD-2-Clause
// New: tests for Shared (docs/design/SHARED.md §5). One serialized suite: the live counter and
// `Heap.failAfter` are globals. `.serialized` orders tests only within this suite: swift-testing
// may run it in parallel with AllocTests, which also drives `Heap.failAfter`, so cross-suite
// exclusion is NOT enforced here (it would need support in `Alloc`; see the status file).
import Alloc
import Foundation
import Shared
import Synchronization
import Testing

struct Method: ~Copyable {
    var data: SharedBytes
    borrowing func clone() -> Method { Method(data: data.clone()) }
}

struct FieldUnit: ~Copyable {
    var connection: SharedBytes?
    borrowing func clone() -> FieldUnit { FieldUnit(connection: connection.clone()) }
}

struct Cursor: ~Copyable {
    let data: SharedBytes
    var pos = 0
    init(_ data: consuming SharedBytes) { self.data = data }
    mutating func next() -> UInt8? {
        if pos >= data.count { return nil }
        pos += 1
        return data.span[pos - 1]
    }
}

func same(_ a: borrowing SharedBytes?, _ b: borrowing SharedBytes?) -> Bool {
    switch a {
    case .none:
        switch b {
        case .none: return true
        case .some: return false
        }
    case .some(let x):
        switch b {
        case .none: return false
        case .some(let y): return x == y
        }
    }
}

func bytes(_ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) } }

func make(_ a: [UInt8]) -> SharedBytes { SharedBytes(copying: a.span) }

@Suite(.serialized) struct SharedTests {
    init() { Heap.failAfter(nil) }

    @Test func copiesAndReads() {
        let src = bytes(37)
        do {
            let a = make(src)
            let n = a.count, empty = a.isEmpty
            #expect(n == 37)
            #expect(!empty)
            var ok = true
            let s = a.span
            for i in 0..<37 where s[i] != src[i] { ok = false }
            #expect(ok)
        }
        #expect(SharedDebug.live == 0)
    }

    @Test func liveCountAcrossClones() {
        #expect(SharedDebug.live == 0)
        do {
            let a = make(bytes(8))
            #expect(SharedDebug.live == 1)
            let b = a.clone()
            let c = b.clone()
            #expect(SharedDebug.live == 1)
            _ = consume a
            #expect(SharedDebug.live == 1)
            _ = consume c
            #expect(SharedDebug.live == 1)
            let n = b.count
            #expect(n == 8)
        }
        #expect(SharedDebug.live == 0)
    }

    @Test func wideElementsAreAligned() {
        let src: [UInt64] = [1, 2, 3, 0xFFFF_FFFF_FFFF_FFFF]
        let a = SharedArray<UInt64>(copying: src.span)
        let s = a.span
        let ok = s.count == 4 && s[0] == 1 && s[3] == 0xFFFF_FFFF_FFFF_FFFF
        #expect(ok)
        let addr = s.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        #expect(addr % UInt(MemoryLayout<UInt64>.alignment) == 0)
    }

    @Test func maxAlignmentElementsAreAligned() {
        let before = SharedDebug.live
        do {
            let src: [Wide16] = [Wide16(a: 7), Wide16(a: 9), Wide16(a: 11)]
            let a = SharedArray<Wide16>(copying: src.span)
            let s = a.span
            let ok = s.count == 3 && s[0].a == 7 && s[1].a == 9 && s[2].a == 11
            #expect(ok)
            #expect(SharedDebug.live == before + 1)
            let addr = s.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
            #expect(addr % 16 == 0)
            let b = a.clone()
            let bAddr = b.span.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
            #expect(bAddr == addr)
        }
        #expect(SharedDebug.live == before)
    }

    @Test func equalityComparesContent() {
        let a = make(bytes(5)), b = make(bytes(5)), c = make([1, 2, 3])
        let ab = a == b, ac = a == c
        #expect(ab)
        #expect(!ac)
        let d = make([1, 2, 3, 4, 5])
        let ad = a == d
        #expect(!ad)
        let e = make([]), f = make([])
        let emptyOK = e.isEmpty && e.count == 0 && e.span.count == 0
        let ef = e == f, ec = e == c
        #expect(emptyOK)
        #expect(ef)
        #expect(!ec)
    }

    @Test func emptySliceAllocatesAndFrees() {
        do {
            let e = make([])
            #expect(SharedDebug.live == 1)
            let e2 = e.clone()
            let empty = e2.isEmpty
            #expect(empty)
        }
        #expect(SharedDebug.live == 0)
    }

    @Test func optionalClone() {
        let none: SharedBytes? = nil
        let noneClone = none.clone()
        let isNone = noneClone == nil
        #expect(isNone)
        let some: SharedBytes? = make([9, 9])
        let copy = some.clone()
        #expect(SharedDebug.live == 1)
        let eq = same(some, copy)
        #expect(eq)
        _ = consume some
        _ = consume copy
        #expect(SharedDebug.live == 0)
    }

    /// A method whose node is deleted while its cursor still reads.
    @Test func methodDeletedWhileCursorReads() {
        var table: Method? = Method(data: make(bytes(16)))
        var cursor = Cursor(table!.data.clone())
        #expect(SharedDebug.live == 1)
        table = nil
        #expect(SharedDebug.live == 1)
        var sum = 0
        while let b = cursor.next() { sum += Int(b) }
        #expect(sum == bytes(16).reduce(0) { $0 + Int($1) })
        _ = consume cursor
        #expect(SharedDebug.live == 0)
    }

    /// Three field units sharing one connection, freed with the method's temporaries.
    @Test func fieldUnitsShareConnection() {
        let method = Method(data: make(bytes(4)))
        var temps = TryArray<FieldUnit>()
        do {
            let conn: SharedBytes? = make([0x5b, 1, 2])
            for _ in 0..<3 { temps.tryAppendOrTrap(FieldUnit(connection: conn.clone())) }
            #expect(SharedDebug.live == 2)
        }
        #expect(SharedDebug.live == 2)
        temps.removeAll()
        #expect(SharedDebug.live == 1)
        _ = consume method
        #expect(SharedDebug.live == 0)
    }

    @Test func tryCopyingFailsCleanly() {
        let src = bytes(10)
        Heap.failAfter(0)
        defer { Heap.failAfter(nil) }
        do {
            let a = try SharedBytes(tryCopying: src.span)
            _ = consume a
            Issue.record("expected noMemory")
        } catch {
            #expect(error == .noMemory)
        }
        #expect(SharedDebug.live == 0)
        // Negative control: with a budget of one, the same call succeeds and frees.
        Heap.failAfter(1)
        do {
            let a = try SharedBytes(tryCopying: src.span)
            let n = a.count
            #expect(n == 10)
            #expect(SharedDebug.live == 1)
        } catch { Issue.record("unexpected failure") }
        #expect(SharedDebug.live == 0)
    }

    /// 8 OS threads x 100 000 clone/drop pairs on one value.
    @Test func concurrentCloneDropStress() {
        let expected = 8 * 100_000 * Int(bytes(64)[3])
        // Threads capture only `slot`. Each loads the Holder into a local that ends before its
        // `done.signal()`, so once all 8 signals are in, no thread holds the Holder (closure
        // teardown after the signal releases only `slot`, which is not the Holder).
        let slot = Slot(Holder(make(bytes(64))))
        let tally = Tally()
        let done = DispatchSemaphore(value: 0)
        for _ in 0..<8 {
            let t = Thread {
                var n = 0
                do {
                    let h = slot.holder!
                    for _ in 0..<100_000 {
                        let c = h.value.clone()
                        n &+= Int(c.span[3])
                    }
                }
                tally.total.wrappingAdd(n, ordering: .sequentiallyConsistent)
                done.signal()
            }
            t.start()
        }
        for _ in 0..<8 { done.wait() }
        #expect(tally.total.load(ordering: .sequentiallyConsistent) == expected)
        #expect(SharedDebug.live == 1)
        slot.holder = nil
        #expect(SharedDebug.live == 0)
    }
}

/// Owns the Holder for the stress test; written only by the main thread after all threads signal.
final class Slot: @unchecked Sendable {
    nonisolated(unsafe) var holder: Holder?
    init(_ h: Holder) { holder = h }
}

final class Tally: Sendable {
    let total = Atomic<Int>(0)
}

/// 16-byte alignment (Swift's maximum), above the header's 8: exercises the `max` in the layout.
@_alignment(16)
struct Wide16: BitwiseCopyable { var a: UInt64 }

/// A noncopyable handle cannot be captured by an escaping task closure; the box can.
final class Holder: Sendable {
    let value: SharedBytes
    init(_ v: consuming SharedBytes) { value = v }
}

extension TryArray where Element: ~Copyable {
    mutating func tryAppendOrTrap(_ e: consuming Element) {
        do throws(AllocError) { try tryAppend(e) } catch { preconditionFailure("alloc") }
    }
}
