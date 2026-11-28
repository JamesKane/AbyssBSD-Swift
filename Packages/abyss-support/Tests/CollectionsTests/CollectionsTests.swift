// SPDX-License-Identifier: BSD-2-Clause
// New: tests for Collections (docs/design/COLLECTIONS.md §3): model tests against Swift's
// own collections from a fixed seed, and drop counting for ~Copyable values. The Deque.reserve
// failure tests (ALLOC.md §5) use Heap.failAfter, which is per thread, so they need no
// exclusion from the other suites.
import Alloc
import Collections
import Testing

/// SplitMix64: a fixed, portable sequence, so a failure reproduces.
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

/// Counts live values, so a test sees every leak and every double drop.
final class Tally { var live = 0 }
struct Tracked: ~Copyable {
    let id: UInt64
    let tally: Tally
    init(_ id: UInt64, _ tally: Tally) { self.id = id; self.tally = tally; tally.live += 1 }
    deinit { tally.live -= 1 }
}

/// 6.4 refuses `x?.id` on a ~Copyable optional ("consumed more than once"); `if let` works.
func id(_ t: consuming Tracked?) -> UInt64? { if let t { return t.id }; return nil }
func keyAndID(_ e: consuming OrderedMap<UInt64, Tracked>.Entry?) -> (UInt64, UInt64)? {
    if let e { return (e.key, e.value.id) }
    return nil
}

func contents(_ m: borrowing OrderedMap<UInt64, Tracked>) -> [(UInt64, UInt64)] {
    var out: [(UInt64, UInt64)] = []
    m.forEach { k, v in out.append((k, v.id)); return true }
    return out
}

@Test func orderedMapMatchesAModel() {
    var rng = Rng(state: 1)
    let tally = Tally()
    do {
        var m = OrderedMap<UInt64, Tracked>()
        var model: [UInt64: UInt64] = [:]
        for step in 0..<4000 {
            let k = rng.below(200), v = rng.next()
            switch rng.below(8) {
            case 0, 1, 2:
                let oldID = id(m.insert(k, Tracked(v, tally)))
                #expect(oldID == model[k], "step \(step)")
                model[k] = v
            case 3:
                let removedID = id(m.remove(k))
                #expect(removedID == model.removeValue(forKey: k), "step \(step)")
            case 4:
                #expect(m.withValue(k) { $0.id } == model[k])
                #expect(m.contains(k) == (model[k] != nil))
            case 5:
                let r = m.update(k, orInsert: { Tracked(v, tally) }) { $0.id }
                if model[k] == nil { model[k] = v }
                #expect(r == model[k])
            case 6:
                // A range in both directions, and early exit.
                let lo = rng.below(200), hi = lo + rng.below(60)
                var got: [UInt64] = []
                m.forEach(from: .included(lo), to: .excluded(hi)) { key, _ in got.append(key); return true }
                #expect(got == model.keys.filter { $0 >= lo && $0 < hi }.sorted())
                var rev: [UInt64] = []
                m.forEach(from: .excluded(lo), to: .included(hi), reversed: true) { key, _ in rev.append(key); return rev.count < 3 }
                #expect(rev == Array(model.keys.filter { $0 > lo && $0 <= hi }.sorted(by: >).prefix(3)))
            default:
                #expect(m.firstKey(atLeast: k) == model.keys.filter { $0 >= k }.min())
                #expect(m.firstKey(greaterThan: k) == model.keys.filter { $0 > k }.min())
                #expect(m.lastKey(atMost: k) == model.keys.filter { $0 <= k }.max())
                #expect(m.lastKey(lessThan: k) == model.keys.filter { $0 < k }.max())
            }
            #expect(m.count == model.count)
        }
        #expect(contents(m).map(\.0) == model.keys.sorted())
        #expect(contents(m).map(\.1) == model.keys.sorted().map { model[$0]! })
        #expect(tally.live == model.count)
    }
    #expect(tally.live == 0, "the map's deinit drops every value once")
}

@Test func orderedMapBulkOperations() {
    let tally = Tally()
    do {
        var m = OrderedMap<UInt64, Tracked>()
        for k in stride(from: UInt64(0), to: 100, by: 1) { m.insert(k, Tracked(k * 10, tally)) }
        let tail = m.split(from: 60)
        #expect(m.count == 60 && tail.count == 40)
        #expect(m.lastKey == 59 && tail.firstKey == 60 && tail.lastKey == 99)
        #expect(tail.withValue(75) { $0.id } == 750)
        m.removeAll { k, _ in k % 2 == 1 }
        #expect(m.count == 30 && contents(m).allSatisfy { $0.0 % 2 == 0 })
        m.updateEach(from: .included(10), to: .included(20)) { _, v in v = Tracked(v.id + 1, tally); return true }
        #expect(m.withValue(10) { $0.id } == 101 && m.withValue(22) { $0.id } == 220)
        let first = keyAndID(m.removeFirst())
        #expect(first?.0 == 0 && first?.1 == 0)
        let last = keyAndID(m.removeLast())
        #expect(last?.0 == 58)
        #expect(tally.live == 28 + 40)
        _ = consume tail
        #expect(tally.live == 28)
        m.removeAll()
        #expect(m.isEmpty && tally.live == 0)
        let none = keyAndID(m.removeFirst())
        let emptyTail = m.split(from: 0).isEmpty
        #expect(none == nil && m.firstKey == nil && emptyTail)
    }
    #expect(tally.live == 0)
    // Copyable values get a subscript.
    var c = OrderedMap<UInt32, Int>()
    c.insert(3, 30); c.insert(1, 10)
    #expect(c[1] == 10 && c[2] == nil)
}

@Test func orderedSetMatchesAModel() {
    var rng = Rng(state: 7)
    var s = OrderedSet<Int32>()
    var model = Set<Int32>()
    for _ in 0..<3000 {
        let e = Int32(truncatingIfNeeded: rng.below(300)) - 150
        switch rng.below(4) {
        case 0, 1: #expect(s.insert(e) == model.insert(e).inserted)
        case 2: #expect(s.remove(e) == (model.remove(e) != nil))
        default:
            #expect(s.contains(e) == model.contains(e))
            #expect(s.first(atLeast: e) == model.filter { $0 >= e }.min())
            #expect(s.last(lessThan: e) == model.filter { $0 < e }.max())
        }
    }
    var all: [Int32] = []
    s.forEach { all.append($0); return true }
    #expect(all == model.sorted() && s.first == model.min() && s.last == model.max())
    let tail = s.split(from: 0)
    var t: [Int32] = []
    tail.forEach { t.append($0); return true }
    #expect(t == model.filter { $0 >= 0 }.sorted() && s.count == model.filter { $0 < 0 }.count)
    s.removeAll { $0 % 3 == 0 }
    var r: [Int32] = []
    s.forEach(reversed: true) { r.append($0); return true }
    #expect(r == model.filter { $0 < 0 && $0 % 3 != 0 }.sorted(by: >))
}

@Test func dequeMatchesAModel() {
    var rng = Rng(state: 42)
    let tally = Tally()
    do {
        var d = Deque<Tracked>()
        var model: [UInt64] = []
        for step in 0..<5000 {
            let v = rng.next()
            switch rng.below(6) {
            case 0: d.append(Tracked(v, tally)); model.append(v)
            case 1: d.prepend(Tracked(v, tally)); model.insert(v, at: 0)
            case 2:
                let got = id(d.popFirst())
                #expect(got == (model.isEmpty ? nil : model.removeFirst()), "step \(step)")
            case 3:
                let got = id(d.popLast())
                #expect(got == model.popLast(), "step \(step)")
            case 4:
                if !model.isEmpty {
                    let i = Int(rng.below(UInt64(model.count)))
                    #expect(d.withElement(at: i) { $0.id } == model[i])
                }
            default:
                // Alternating ends must stay cheap and correct (the half-refill).
                if let e = d.popFirst() { #expect(e.id == model.removeFirst()) }
                if let e = d.popLast() { #expect(e.id == model.removeLast()) }
            }
            #expect(d.count == model.count)
        }
        var all: [UInt64] = []
        d.forEach { all.append($0.id); return true }
        #expect(all == model)
        d.removeAll { $0.id % 2 == 0 }
        all = []
        d.forEach { all.append($0.id); return true }
        #expect(all == model.filter { $0 % 2 != 0 })
        #expect(tally.live == all.count)
    }
    #expect(tally.live == 0)
}

func ids(_ d: borrowing Deque<Tracked>) -> [UInt64] {
    var out: [UInt64] = []
    d.forEach { out.append($0.id); return true }
    return out
}

/// A wrapped deque (head not at slot 0), so a failed growth must keep the ring intact.
func wrappedDeque(_ tally: Tally) -> Deque<Tracked> {
    var d = Deque<Tracked>(capacity: 8)
    for i in 0..<8 { d.append(Tracked(UInt64(i), tally)) }
    for _ in 0..<3 { _ = d.popFirst() }
    for i in 8..<11 { d.append(Tracked(UInt64(i), tally)) }
    return d
}

@Test func dequeFailedReserveChangesNothing() {
    let tally = Tally()
    do {
        var d = wrappedDeque(tally)
        let cap = d.capacity
        let before = ids(d)
        #expect(d.count == cap)
        Heap.failAfter(0)
        defer { Heap.failAfter(nil) }
        #expect(throws: AllocError.noMemory) { try d.reserve(1) }
        #expect(throws: AllocError.noMemory) { try d.reserve(Int.max) }
        #expect(d.count == 8 && d.capacity == cap)
        #expect(ids(d) == before)
        #expect(tally.live == 8)
        Heap.failAfter(nil)
        // Still a working ring after the failures.
        d.prepend(Tracked(100, tally))
        #expect(ids(d) == [100] + before)
        #expect(id(d.popLast()) == before.last)
    }
    #expect(tally.live == 0)
}

@Test func dequeReserveThenPushNeverAllocates() throws {
    let tally = Tally()
    do {
        var d = wrappedDeque(tally)
        try d.reserve(10)
        #expect(d.capacity >= 18)
        let before = ids(d)
        Heap.failAfter(0)
        defer { Heap.failAfter(nil) }
        for i in 0..<5 { d.append(Tracked(UInt64(200 + i), tally)) }
        for i in 0..<5 { d.prepend(Tracked(UInt64(300 + i), tally)) }
        #expect(d.count == 18)
        #expect(ids(d) == (0..<5).reversed().map { UInt64(300 + $0) } + before + (0..<5).map { UInt64(200 + $0) })
        try d.reserve(0)  // within capacity: no allocation
        #expect(tally.live == 18)
    }
    #expect(tally.live == 0)
}

@Test func dequeReserveIsNeededToPushWhenFull() {
    // The negative control: full, with no reserve, the push would allocate, so reserve throws.
    var d = Deque<Int>()
    for i in 0..<4 { d.append(i) }
    #expect(d.count == d.capacity)
    Heap.failAfter(0)
    defer { Heap.failAfter(nil) }
    #expect(throws: AllocError.noMemory) { try d.reserve(1) }
    #expect(d.capacity == 4)
}

/// Not a test of correctness: the numbers COLLECTIONS.md §4 asks for, to decide when a
/// B-tree must replace the sorted array. Run with ABYSS_BENCH=1; skipped otherwise.
@Test(.enabled(if: Environment.bench)) func benchmarkOrderedMap() {
    for n in [10, 1000, 100_000] {
        var rng = Rng(state: 3)
        let clock = ContinuousClock()
        var m = OrderedMap<UInt64, UInt64>()
        let insert = clock.measure { for _ in 0..<n { m.insert(rng.next(), 1) } }
        var hits = 0
        let lookup = clock.measure { for _ in 0..<n { if m.contains(rng.next()) { hits += 1 } } }
        print("OrderedMap n=\(n): insert \(insert / n) each, lookup \(lookup / n) each (\(hits) hits)")
    }
}

enum Environment {
    static var bench: Bool {
        #if canImport(Glibc)
        return getenvBench()
        #else
        return false
        #endif
    }
}
#if canImport(Glibc)
import Glibc
func getenvBench() -> Bool { getenv("ABYSS_BENCH") != nil }
#endif

// MARK: Added after the independent review (2026-11-28)

struct MakeFailed: Error {}

@Test func updateOrInsertAndAThrowingBody() {
    var m = OrderedMap<UInt32, Int>()
    m.insert(1, 10); m.insert(3, 30)
    // The value is inserted before the body runs (as entry().or_insert_with()), so a body that
    // throws leaves the new entry in place and the map consistent.
    var threw = false
    do throws(MakeFailed) {
        try m.update(2, orInsert: { 20 }) { (_: inout Int) throws(MakeFailed) in throw MakeFailed() }
    } catch { threw = true }
    #expect(threw)
    #expect(m.count == 3 && m[2] == 20 && m[1] == 10 && m[3] == 30)
    m.remove(2)
    let v = m.update(2, orInsert: { 20 }) { v -> Int in v += 1; return v }
    #expect(v == 21 && m[2] == 21 && m.count == 3)
    #expect(m.update(9) { $0 } == nil)
    #expect(m.update(1) { v -> Int in v *= 2; return v } == 20)
}

@Test func removeAllVisitsInAscendingOrderLikeRetain() {
    var m = OrderedMap<UInt32, Int>()
    for k in [5, 1, 4, 2, 3] as [UInt32] { m.insert(k, Int(k) * 10) }
    var visited: [UInt32] = []
    m.removeAll { k, v in visited.append(k); v += 1; return k % 2 == 0 }
    #expect(visited == [1, 2, 3, 4, 5])
    #expect(m[1] == 11 && m[3] == 31 && m[5] == 51 && m.count == 3, "kept values may change, as retain_mut")
    // A throw part-way keeps everything not yet visited.
    var stopped = false
    do throws(MakeFailed) {
        try m.removeAll { (k, _) throws(MakeFailed) -> Bool in if k == 3 { throw MakeFailed() }; return true }
    } catch { stopped = true }
    #expect(stopped)
    #expect(m.count == 2 && m[1] == nil && m[3] == 31 && m[5] == 51)
    var s = OrderedSet<UInt8>()
    for e in [9, 3, 7, 1] as [UInt8] { s.insert(e) }
    var seen: [UInt8] = []
    s.removeAll { seen.append($0); return $0 > 5 }
    #expect(seen == [1, 3, 7, 9] && s.count == 2 && s.contains(3) && !s.contains(9))
}

@Test func boundsInEveryShape() {
    var m = OrderedMap<Int32, Int32>()
    for k in Int32(0)..<10 { m.insert(k, k) }
    func keys(_ lo: KeyBound<Int32>, _ hi: KeyBound<Int32>, reversed: Bool = false) -> [Int32] {
        var out: [Int32] = []
        m.forEach(from: lo, to: hi, reversed: reversed) { k, _ in out.append(k); return true }
        return out
    }
    #expect(keys(.unbounded, .excluded(3)) == [0, 1, 2])
    #expect(keys(.excluded(7), .unbounded) == [8, 9])
    #expect(keys(.excluded(2), .excluded(5)) == [3, 4])
    #expect(keys(.included(4), .included(4)) == [4])
    #expect(keys(.included(4), .excluded(4)) == [])
    #expect(keys(.included(20), .unbounded) == [])
    #expect(keys(.unbounded, .included(2), reversed: true) == [2, 1, 0])
    m.updateEach(from: .included(7), reversed: true) { k, v in v = -k; return k > 8 }
    #expect(m[9] == -9 && m[8] == -8 && m[7] == 7, "reversed, and stopped after 8")
    var s = OrderedSet<Int32>()
    for e in Int32(0)..<10 { s.insert(e * 2) }
    var got: [Int32] = []
    s.forEach(from: .excluded(4), to: .included(12), reversed: true) { got.append($0); return true }
    #expect(got == [12, 10, 8, 6])
    #expect(s.first(greaterThan: 6) == 8 && s.last(atMost: 7) == 6 && s.last(atMost: -1) == nil)
    #expect(s.removeFirst() == 0 && s.removeLast() == 18 && s.count == 8)
}

@Test func dequeAccessPeeksAndCapacity() {
    let tally = Tally()
    do {
        var d = Deque<Tracked>(capacity: 4)
        #expect(d.capacity == 4)
        #expect(d.withFirst { $0.id } == nil && d.withLast { $0.id } == nil && d.updateFirst { $0.id } == nil)
        // Wrap the ring: push at both ends past the capacity.
        for i in UInt64(0)..<3 { d.append(Tracked(i, tally)) }
        d.prepend(Tracked(100, tally))
        #expect(d.capacity == 4)
        d.append(Tracked(3, tally))             // grows, keeping the order
        #expect(d.capacity == 8)
        var order: [UInt64] = []
        d.forEach { order.append($0.id); return true }
        #expect(order == [100, 0, 1, 2, 3])
        var rev: [UInt64] = []
        d.forEach(reversed: true) { rev.append($0.id); return rev.count < 2 }
        #expect(rev == [3, 2])
        #expect(d.withFirst { $0.id } == 100 && d.withLast { $0.id } == 3)
        d.updateElement(at: 2) { $0 = Tracked(41, tally) }
        _ = d.updateLast { $0 = Tracked(99, tally) }
        #expect(d.withElement(at: 2) { $0.id } == 41 && d.withLast { $0.id } == 99)
        // Pops don't shrink or reallocate.
        let capacity = d.capacity
        _ = d.popFirst(); _ = d.popLast()
        #expect(d.capacity == capacity && d.count == 3)
        var visited: [UInt64] = []
        d.removeAll { e in visited.append(e.id); return e.id == 41 }
        #expect(visited == [0, 41, 2] && d.count == 2 && d.capacity == capacity)
        #expect(tally.live == 2)
        d.removeAll()
        #expect(d.isEmpty && d.capacity == capacity && tally.live == 0)
        d.append(Tracked(7, tally))
        let seven = id(d.popFirst())
        #expect(seven == 7)
    }
    #expect(tally.live == 0)
}

// MARK: Added after review cycle 2 (2026-11-28)

@Test func dequeRemoveAllThatThrowsOnAWrappedRing() {
    let tally = Tally()
    do {
        var d = Deque<Tracked>(capacity: 8)
        // Wrap the ring: head moves past the end before the elements go in.
        for i in UInt64(0)..<6 { d.append(Tracked(i, tally)) }
        for _ in 0..<5 { _ = d.popFirst() }
        for i in UInt64(10)..<16 { d.prepend(Tracked(i, tally)) }   // 15 14 13 12 11 10 5
        var stopped = false
        do throws(MakeFailed) {
            try d.removeAll { (e: inout Tracked) throws(MakeFailed) -> Bool in
                if e.id == 11 { throw MakeFailed() }
                return e.id % 2 == 0   // removes 14 and 12 before the throw
            }
        } catch { stopped = true }
        #expect(stopped)
        var order: [UInt64] = []
        d.forEach { order.append($0.id); return true }
        #expect(order == [15, 13, 11, 10, 5], "visited ones compacted, the rest kept in order")
        #expect(tally.live == 5 && d.count == 5)
    }
    #expect(tally.live == 0)
}

@Test func boundsThatRustRejectsTrap() async {
    await #expect(processExitsWith: .failure) {
        var m = OrderedMap<Int, Int>()
        m.insert(1, 1)
        m.forEach(from: .included(5), to: .excluded(2)) { _, _ in true }
    }
    await #expect(processExitsWith: .failure) {
        let s = OrderedSet<Int>()
        s.forEach(from: .excluded(3), to: .excluded(3)) { _ in true }
    }
}
