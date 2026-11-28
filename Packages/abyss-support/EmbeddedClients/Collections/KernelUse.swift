// SPDX-License-Identifier: BSD-2-Clause
// New: an Embedded client of Collections (the driver's client check): the shapes kernel code
// uses (owners as values, range walks, a work queue). They allocate, but must not reach ARC.
import Collections

struct Frame: ~Copyable {
    let base: UInt64
    deinit { release(base) }
}
@inline(never) func release(_ base: UInt64) {}

/// A tuple key as a named struct (COLLECTIONS.md §4 Q2).
struct InodeOffset: Comparable, BitwiseCopyable {
    var inode: UInt64, offset: UInt64
    static func < (a: Self, b: Self) -> Bool { (a.inode, a.offset) < (b.inode, b.offset) }
}

@c func collectionsClientMap(_ n: UInt64) -> UInt64 {
    var map = OrderedMap<UInt64, Frame>()
    var i: UInt64 = 0
    while i < n { map.insert(i &* 4096, Frame(base: i)); i &+= 1 }
    var sum: UInt64 = 0
    map.forEach(from: .included(4096), to: .excluded(40960)) { k, f in sum &+= k &+ f.base; return true }
    _ = map.update(8192) { f in f = Frame(base: 99) }
    let tail = map.split(from: 16 * 4096)
    map.removeAll { k, _ in k % 8192 == 0 }
    var cache = OrderedMap<InodeOffset, UInt32>()
    cache.insert(InodeOffset(inode: 2, offset: 0), 1)
    return sum &+ UInt64(tail.count) &+ UInt64(map.count) &+ UInt64(cache[InodeOffset(inode: 2, offset: 0)] ?? 0)
}

@c func collectionsClientQueue(_ n: UInt32) -> UInt32 {
    var q = Deque<Frame>()
    var set = OrderedSet<UInt32>()
    var i: UInt32 = 0
    while i < n { q.append(Frame(base: UInt64(i))); set.insert(i % 7); i &+= 1 }
    var got: UInt32 = 0
    while let f = q.popFirst() { got &+= UInt32(truncatingIfNeeded: f.base) }
    return got &+ UInt32(set.count) &+ (set.first(atLeast: 3) ?? 0)
}
