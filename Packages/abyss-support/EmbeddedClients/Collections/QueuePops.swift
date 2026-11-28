// SPDX-License-Identifier: BSD-2-Clause
// New: an Embedded client of Collections: what kernel code may do to a Deque under a
// spinlock or in an interrupt path. Pops, peeks and removeAll(where:) must not allocate
// (VecDeque's don't), so this whole file is held to no allocation.
// expect: no-alloc
import Collections

nonisolated(unsafe) var pending = Deque<UInt64>()

@c func queueClientDrain() -> UInt64 {
    var sum: UInt64 = 0
    while let x = pending.popFirst() { sum &+= x }
    if let last = pending.popLast() { sum &+= last }
    sum &+= pending.withFirst { $0 } ?? 0
    sum &+= pending.withLast { $0 } ?? 0
    _ = pending.updateFirst { $0 &+= 1 }
    pending.removeAll { $0 % 2 == 0 }
    return sum &+ UInt64(pending.count)
}
