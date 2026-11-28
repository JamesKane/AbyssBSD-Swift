// SPDX-License-Identifier: BSD-2-Clause
// New: the ARC-free replacement for Rust's VecDeque (docs/design/COLLECTIONS.md §2.3).
//
// A ring buffer over a UniqueArray of optional slots: `head` is the first element's slot,
// and `size` slots from it (wrapping) are full. Pops, peeks, indexing and removeAll(where:)
// never allocate, as VecDeque's don't, so kernel code may pop under a spinlock or in an
// interrupt path. Only a push into a full buffer grows it (doubling), and that allocation
// traps on failure, as VecDeque::push_back's does. Reserve capacity ahead where a push must
// not allocate. No `unsafe`: an element moves with Optional.take() and assignment.

/// A double-ended queue, for `VecDeque<Element>`.
@frozen
public struct Deque<Element: ~Copyable>: ~Copyable {
    @usableFromInline var slots: UniqueArray<Element?>
    @usableFromInline var head: Int
    @usableFromInline var size: Int

    @inlinable public init() { slots = UniqueArray(); head = 0; size = 0 }

    /// A deque with room for `capacity` elements before a push allocates.
    @inlinable
    public init(capacity: Int) {
        self.init()
        reserveCapacity(capacity)
    }

    @inlinable public var count: Int { size }
    @inlinable public var isEmpty: Bool { size == 0 }
    /// Elements it can hold before a push allocates.
    @inlinable public var capacity: Int { slots.count }

    /// The slot of logical position `i` (0 is the first element).
    @inlinable
    func slot(_ i: Int) -> Int {
        let s = head + i
        return s < slots.count ? s : s - slots.count
    }

    /// Grows to hold at least `n` elements **in total**, keeping their order. Rust's
    /// `reserve(additional)` is relative: port `q.reserve(n)` as `q.reserveCapacity(q.count + n)`.
    @inlinable
    public mutating func reserveCapacity(_ n: Int) {
        guard n > slots.count else { return }
        var bigger = UniqueArray<Element?>(capacity: n)
        for i in 0..<size {
            bigger.append(slots[slot(i)].take())
        }
        while bigger.count < n { bigger.append(nil) }
        slots = bigger
        head = 0
    }

    @inlinable
    mutating func growIfFull() {
        if size == slots.count { reserveCapacity(max(4, 2 * slots.count)) }
    }

    /// `push_back`
    @inlinable
    public mutating func append(_ e: consuming Element) {
        growIfFull()
        slots[slot(size)] = consume e
        size += 1
    }

    /// `push_front`
    @inlinable
    public mutating func prepend(_ e: consuming Element) {
        growIfFull()
        head = head == 0 ? slots.count - 1 : head - 1
        slots[head] = consume e
        size += 1
    }

    /// `pop_front`; never allocates.
    @inlinable
    public mutating func popFirst() -> Element? {
        guard size > 0 else { return nil }
        let x = slots[head].take()
        head = slot(1)
        size -= 1
        return x
    }

    /// `pop_back`; never allocates.
    @inlinable
    public mutating func popLast() -> Element? {
        guard size > 0 else { return nil }
        let x = slots[slot(size - 1)].take()
        size -= 1
        return x
    }

    // MARK: Access

    /// Calls `body` with the element at position `i` (0 is the first), as `VecDeque` indexing.
    @inlinable
    public func withElement<R, E: Error>(at i: Int, _ body: (borrowing Element) throws(E) -> R) throws(E) -> R {
        precondition(i >= 0 && i < size, "Deque index out of range")
        switch slots[slot(i)] {
        case .some(let e): return try body(e)
        case .none: preconditionFailure("Deque slot empty")
        }
    }

    /// Calls `body` with the element at position `i` to change it, as `get_mut`.
    @inlinable
    public mutating func updateElement<R, E: Error>(at i: Int, _ body: (inout Element) throws(E) -> R) throws(E) -> R {
        precondition(i >= 0 && i < size, "Deque index out of range")
        // Move the element out with take(), change it, and put it back. On 6.4, in generic
        // ~Copyable code, `swap(&slots[s], &local)` lost or duplicated values in this module's
        // drop-count tests; take() and plain assignment don't (COLLECTIONS.md §5).
        let s = slot(i)
        guard var e = slots[s].take() else { preconditionFailure("Deque slot empty") }
        let r: R
        do throws(E) {
            r = try body(&e)
        } catch {
            slots[s] = consume e
            throw error
        }
        slots[s] = consume e
        return r
    }

    /// Calls `body` with the first element, as `front()`; nil if empty.
    @inlinable
    public func withFirst<R, E: Error>(_ body: (borrowing Element) throws(E) -> R) throws(E) -> R? {
        size == 0 ? nil : try withElement(at: 0, body)
    }

    /// Calls `body` with the last element, as `back()`; nil if empty.
    @inlinable
    public func withLast<R, E: Error>(_ body: (borrowing Element) throws(E) -> R) throws(E) -> R? {
        size == 0 ? nil : try withElement(at: size - 1, body)
    }

    /// `front_mut()`
    @inlinable
    public mutating func updateFirst<R, E: Error>(_ body: (inout Element) throws(E) -> R) throws(E) -> R? {
        size == 0 ? nil : try updateElement(at: 0, body)
    }

    /// `back_mut()`
    @inlinable
    public mutating func updateLast<R, E: Error>(_ body: (inout Element) throws(E) -> R) throws(E) -> R? {
        size == 0 ? nil : try updateElement(at: size - 1, body)
    }

    /// Calls `body` for each element in order (or reversed) until it returns false: `iter()`.
    @inlinable
    public func forEach<E: Error>(reversed: Bool = false, _ body: (borrowing Element) throws(E) -> Bool) throws(E) {
        var n = 0
        while n < size {
            let i = reversed ? size - 1 - n : n
            let go: Bool
            switch slots[slot(i)] {
            case .some(let e): go = try body(e)
            case .none: preconditionFailure("Deque slot empty")
            }
            if !go { return }
            n += 1
        }
    }

    /// Removes every element for which `shouldRemove` is true, keeping the order: `retain` /
    /// `retain_mut` with the test inverted. Visits front to back, as Rust's does, and may
    /// change the elements it keeps. In place: never allocates.
    @inlinable
    public mutating func removeAll<E: Error>(where shouldRemove: (inout Element) throws(E) -> Bool) throws(E) {
        var kept = 0
        var i = 0
        defer {
            // Whatever was not visited (a throw) is kept; the removed ones were dropped.
            while i < size {
                if kept != i { slots.swapAt(slot(kept), slot(i)) }
                kept += 1; i += 1
            }
            size = kept
        }
        while i < size {
            let remove = try updateElement(at: i) { (e) throws(E) in try shouldRemove(&e) }
            if remove {
                slots[slot(i)] = nil  // drops it here
            } else {
                if kept != i { slots.swapAt(slot(kept), slot(i)) }
                kept += 1
            }
            i += 1
        }
    }

    /// Removes every element, keeping the capacity.
    @inlinable
    public mutating func removeAll() {
        while popFirst() != nil {}
        head = 0
    }
}
