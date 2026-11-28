// SPDX-License-Identifier: BSD-2-Clause
// New: tests for Alloc (docs/design/ALLOC.md §5): model tests against Swift's Array from a
// fixed seed, drop counting for ~Copyable values, and failure injection. One serialized suite:
// `Heap.failAfter` is a global, so no other test may allocate through Heap while it is set.
import Alloc
import Testing

struct Rng {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: UInt64) -> UInt64 { next() % n }
}

final class Tally { var live = 0 }
struct Tracked: ~Copyable {
    let id: Int
    let tally: Tally
    init(_ id: Int, _ tally: Tally) { self.id = id; self.tally = tally; tally.live += 1 }
    deinit { tally.live -= 1 }
}

func ids(_ a: borrowing TryArray<Tracked>) -> [Int] {
    var out: [Int] = []
    let s = a.span
    var i = 0
    while i < s.count { out.append(s[i].id); i += 1 }
    return out
}

/// 6.4 refuses `x?.id` on a ~Copyable optional ("consumed more than once"); `if let` works.
func idOf(_ t: consuming Tracked?) -> Int? {
    if let t { return t.id }
    return nil
}

func isNil(_ t: consuming Tracked?) -> Bool {
    if let _ = t { return false }
    return true
}

func contents(_ a: borrowing TryArray<Int>) -> [Int] {
    var out: [Int] = []
    let s = a.span
    var i = 0
    while i < s.count { out.append(s[i]); i += 1 }
    return out
}

@Suite(.serialized) struct AllocTests {
    init() { Heap.failAfter(nil) }

    @Test func modelMatchesArray() throws {
        var rng = Rng(state: 7)
        var a = TryArray<Int>()
        var model: [Int] = []
        for step in 0..<6000 {
            switch rng.below(10) {
            case 0, 1, 2:
                let v = Int(truncatingIfNeeded: rng.next())
                try a.tryAppend(v); model.append(v)
            case 3:
                let v = Int(truncatingIfNeeded: rng.next())
                try a.reserve(1)
                let i = Int(rng.below(UInt64(model.count + 1)))
                a.insert(v, at: i); model.insert(v, at: i)
            case 4:
                #expect(a.removeLast() == model.popLast(), "step \(step)")
            case 5:
                if !model.isEmpty {
                    let i = Int(rng.below(UInt64(model.count)))
                    #expect(a.remove(at: i) == model.remove(at: i), "step \(step)")
                }
            case 6:
                if !model.isEmpty {
                    let i = Int(rng.below(UInt64(model.count)))
                    let got = a.swapRemove(at: i)
                    #expect(got == model[i], "step \(step)")
                    model.swapAt(i, model.count - 1); model.removeLast()
                }
            case 7:
                let m = Int(rng.below(5)) + 2
                a.removeAll(where: { $0 & 7 == m & 7 }); model.removeAll(where: { $0 & 7 == m & 7 })
            case 8:
                let n = Int(rng.below(UInt64(model.count + 1)))
                if rng.below(4) == 0 { a.truncate(to: n); model.removeSubrange(n...) }
                else {
                    let add = Int(rng.below(20))
                    try a.reserve(add)
                    #expect(a.capacity >= a.count + add)
                }
            default:
                let add = Int(rng.below(20))
                let before = a.capacity
                try a.reserveExact(add)
                if model.count + add > before { #expect(a.capacity == model.count + add, "step \(step)") }
                else { #expect(a.capacity == before, "step \(step)") }
            }
            #expect(a.count == model.count, "step \(step)")
            #expect(a.count <= a.capacity)
            if step % 25 == 0 { #expect(contents(a) == model, "contents at step \(step)") }
        }
        #expect(contents(a) == model)
        a.removeAll()
        #expect(a.isEmpty && a.capacity > 0)
    }

    @Test func subscriptAndSpans() throws {
        var a = try TryArray<Int>(capacity: 3)
        #expect(a.capacity == 3 && a.isEmpty)
        a.append(1); a.append(2); a.append(3)
        a[1] = 20
        #expect(a[0] == 1 && a[1] == 20 && a[2] == 3)
        var m = a.mutableSpan
        m[2] = 30
        #expect(contents(a) == [1, 20, 30])
        let empty = TryArray<Int>()
        #expect(empty.span.count == 0)
        let src: [Int] = [7, 8, 9]
        try a.append(copying: src.span)
        #expect(contents(a) == [1, 20, 30, 7, 8, 9])
        var b = TryArray<Int>()
        try b.append(copying: a.span)
        let same = a == b
        #expect(same)
        b[0] = 99
        let differ = a != b
        #expect(differ)
        #expect(a.updateElement(at: 0) { $0 += 5; return $0 } == 6)
        #expect(a.withElement(at: 0) { $0 } == 6)
    }

    @Test func growthPolicy() throws {
        var a = TryArray<UInt8>()
        try a.reserve(1)
        #expect(a.capacity == 4)
        a.append(1)
        try a.reserveExact(10)
        #expect(a.capacity == 11)
        try a.reserveExact(2)  // fits: unchanged
        #expect(a.capacity == 11)
        try a.reserve(11)      // want 12: doubles 11 to 22
        #expect(a.capacity == 22)
        var big = TryArray<Int>()
        #expect(throws: AllocError.noMemory) { try big.reserve(Int.max) }
        #expect(throws: AllocError.noMemory) { try big.reserve(Int.max / 8) }
    }

    @Test func dropsExactlyOnce() throws {
        let t = Tally()
        do {
            var a = TryArray<Tracked>()
            for i in 0..<50 { try a.tryAppend(Tracked(i, t)) }  // growth moves, never copies
            #expect(t.live == 50)
            #expect(a.remove(at: 3).id == 3)
            #expect(a.swapRemove(at: 0).id == 0)
            let last = idOf(a.removeLast())
            #expect(last == 48)
            #expect(t.live == 47)
            a.truncate(to: 40)
            #expect(t.live == 40)
            a.removeAll(where: { $0.id % 2 == 0 })
            #expect(t.live == a.count)
            #expect(ids(a).allSatisfy { $0 % 2 == 1 })
            try a.reserve(1)
            a.insert(Tracked(1000, t), at: 2)
            #expect(ids(a)[2] == 1000 && t.live == a.count)
            a.updateElement(at: 0) { $0 = Tracked(555, t) }
            #expect(t.live == a.count)
            a.removeAll()
            #expect(t.live == 0)
            for i in 0..<5 { try a.tryAppend(Tracked(i, t)) }
        }
        #expect(t.live == 0)  // the array's own deinit
    }

    @Test func takeFromOptionalSlots() throws {
        let t = Tally()
        var a = TryArray<Tracked?>()
        try a.tryAppend(Tracked(1, t)); try a.tryAppend(nil); try a.tryAppend(Tracked(3, t))
        let x = a.take(at: 0)
        #expect(t.live == 2)
        let xid = idOf(x)  // consumes it
        #expect(xid == 1)
        let again = isNil(a.take(at: 0))
        let hole = isNil(a.take(at: 1))
        #expect(again && hole)
        #expect(t.live == 1)
        _ = consume a
        #expect(t.live == 0)
    }

    @Test func failedReserveChangesNothing() throws {
        let t = Tally()
        var a = TryArray<Tracked>()
        for i in 0..<8 { try a.tryAppend(Tracked(i, t)) }
        let cap = a.capacity
        let before = ids(a)
        Heap.failAfter(0)
        defer { Heap.failAfter(nil) }
        #expect(throws: AllocError.noMemory) { try a.reserve(cap) }
        #expect(throws: AllocError.noMemory) { try a.reserveExact(cap) }
        #expect(throws: AllocError.noMemory) { try a.tryAppend(Tracked(99, t)) }
        #expect(a.count == 8 && a.capacity == cap)
        #expect(ids(a) == before)
        #expect(t.live == 8)  // the rejected element was dropped, not leaked
        #expect(throws: AllocError.noMemory) { _ = try TryArray<Int>(capacity: 4) }
        Heap.failAfter(nil)
        a.removeAll()
        #expect(t.live == 0)
    }

    @Test func reserveThenAppendNeverAllocates() throws {
        var a = TryArray<Int>()
        try a.reserve(10)
        Heap.failAfter(0)
        defer { Heap.failAfter(nil) }
        for i in 0..<10 { a.append(i) }
        #expect(a.count == 10)
        // Within capacity, tryAppend does not allocate either.
        a.removeLast().map { _ in }
        try a.tryAppend(1)
    }

    @Test func withoutReserveTryAppendThrows() {
        var a = TryArray<Int>()
        Heap.failAfter(0)
        defer { Heap.failAfter(nil) }
        #expect(throws: AllocError.noMemory) { try a.tryAppend(1) }
        #expect(a.count == 0 && a.capacity == 0)
    }

    @Test func failAfterCountsAllocations() throws {
        var a = TryArray<Int>()
        Heap.failAfter(2)
        defer { Heap.failAfter(nil) }
        try a.reserveExact(1)
        try a.reserveExact(2)
        #expect(throws: AllocError.noMemory) { try a.reserveExact(3) }
        #expect(a.capacity == 2)
    }

    @Test func heapAllocatesAligned() {
        let p = Heap.allocate(byteCount: 100, alignment: 64)
        #expect(p != nil)
        if let p { #expect(UInt(bitPattern: p) % 64 == 0); Heap.deallocate(p) }
        let q = Heap.allocate(byteCount: 8, alignment: 1)  // raised to the pointer size
        #expect(q != nil)
        if let q { #expect(UInt(bitPattern: q) % 8 == 0); Heap.deallocate(q) }
        #expect(Heap.allocate(byteCount: 0, alignment: 8) == nil)
        #expect(Heap.allocate(byteCount: 8, alignment: 0) == nil)
        #expect(Heap.allocate(byteCount: 8, alignment: 24) == nil)
        Heap.failAfter(0)
        defer { Heap.failAfter(nil) }
        #expect(Heap.allocate(byteCount: 8, alignment: 8) == nil)
    }
}
