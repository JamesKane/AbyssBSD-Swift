// SPDX-License-Identifier: BSD-2-Clause
// Probe: a minimal owned-storage growable array with fallible reserve.
public enum AllocError: Error { case noMemory }

@safe
public struct TryArray<Element: ~Copyable>: ~Copyable {
    private var base: UnsafeMutablePointer<Element>?
    public private(set) var count: Int
    public private(set) var capacity: Int

    public init() { unsafe base = nil; count = 0; capacity = 0 }

    /// Fallible growth to hold `count + n`.
    public mutating func reserve(_ n: Int) throws(AllocError) {
        let want = count + n
        if want <= capacity { return }
        let newCap = max(want, capacity * 2, 4)
        // Probe: stand-in for the fallible primitive.
        let raw = UnsafeMutableRawPointer.allocate(byteCount: newCap * MemoryLayout<Element>.stride,
                                                   alignment: MemoryLayout<Element>.alignment)
        let p = unsafe raw.bindMemory(to: Element.self, capacity: newCap)
        if let old = unsafe base {
            unsafe p.moveInitialize(from: old, count: count)
            unsafe old.deallocate()
        }
        unsafe base = p
        capacity = newCap
    }

    public mutating func append(_ e: consuming Element) throws(AllocError) {
        try reserve(1)
        unsafe (base! + count).initialize(to: e)
        count &+= 1
    }

    public func withElement<R: ~Copyable, E: Error>(at i: Int, _ body: (borrowing Element) throws(E) -> R) throws(E) -> R {
        precondition(i >= 0 && i < count)
        return try unsafe body((base! + i).pointee)
    }

    deinit {
        if let b = unsafe base {
            unsafe b.deinitialize(count: count)
            unsafe b.deallocate()
        }
    }
}
