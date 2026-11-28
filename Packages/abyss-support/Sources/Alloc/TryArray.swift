// SPDX-License-Identifier: BSD-2-Clause
// New: Rust's `Vec<T>` where it is ever `try_reserve`d (docs/design/ALLOC.md, ADR-0009).
//
// A growable array over storage it owns, allocated through `Heap`, so growth reports
// `AllocError.noMemory` instead of trapping or dereferencing null. Differences from `Vec`:
// - `append` never grows: it traps when full, so reserve first (`tryAppend` grows, fallibly).
//   Rust's infallible `push` has no counterpart: infallible growth traps (ADR-0009 §1).
// - `reserve` doubles the capacity (minimum 4); `reserveExact` grows to exactly
//   `count + additional`. A failure leaves count, capacity and the contents unchanged.
// - `retain` is `removeAll(where:)` with the test inverted. Access is through `span`,
//   `mutableSpan`, `withElement` and `updateElement`, not slices or iterators.
// - `insert` stays within capacity (`Vec::insert` may grow), so the caller reserves.
// - Zero-sized elements never allocate.
// No pointer is public: every `unsafe` here is internal.

@safe
public struct TryArray<Element: ~Copyable>: ~Copyable {
    private var base: UnsafeMutablePointer<Element>?
    public private(set) var count: Int
    public private(set) var capacity: Int

    public init() {
        unsafe base = nil
        count = 0
        capacity = 0
    }

    /// `Vec::try_with_capacity`: exact.
    public init(capacity: Int) throws(AllocError) {
        unsafe base = nil
        count = 0
        self.capacity = 0
        try reserveExact(capacity)
    }

    public var isEmpty: Bool { count == 0 }

    deinit {
        if let b = unsafe base {
            // SAFETY: slots 0..<count are initialised and owned; the block came from Heap.
            unsafe b.deinitialize(count: count)
            if MemoryLayout<Element>.stride != 0 { unsafe Heap.deallocate(UnsafeMutableRawPointer(b)) }
        }
    }

    // MARK: growth

    /// Moves to a block of exactly `newCap` slots. Allocates before touching anything.
    private mutating func grow(to newCap: Int) throws(AllocError) {
        let stride = MemoryLayout<Element>.stride
        if stride == 0 {
            // SAFETY: a zero-sized element is never read or written through memory; any
            // non-null, aligned address will do.
            if unsafe base == nil { unsafe base = UnsafeMutablePointer(bitPattern: MemoryLayout<Element>.alignment) }
            capacity = newCap
            return
        }
        let (bytes, overflow) = newCap.multipliedReportingOverflow(by: stride)
        if overflow { throw .noMemory }
        let align = max(MemoryLayout<Element>.alignment, unsafe MemoryLayout<UnsafeRawPointer>.size)
        // SAFETY: Heap.allocate returns a raw block or nil; used only below.
        guard let raw = unsafe Heap.allocate(byteCount: bytes, alignment: align) else { throw .noMemory }
        // SAFETY: the block holds `newCap` slots of `Element`, aligned for it.
        let p = unsafe raw.bindMemory(to: Element.self, capacity: newCap)
        if let old = unsafe base {
            // SAFETY: `old` holds `count` initialised elements; the new block is larger and
            // disjoint; afterwards the old slots are uninitialised and the block is freed.
            unsafe p.moveInitialize(from: old, count: count)
            unsafe Heap.deallocate(UnsafeMutableRawPointer(old))
        }
        unsafe base = p
        capacity = newCap
    }

    /// `try_reserve`: room for `additional` more elements, growing amortised.
    public mutating func reserve(_ additional: Int) throws(AllocError) {
        precondition(additional >= 0, "TryArray.reserve: negative count")
        let (want, overflow) = count.addingReportingOverflow(additional)
        if overflow { throw .noMemory }
        if want <= capacity { return }
        let (doubled, o2) = capacity.multipliedReportingOverflow(by: 2)
        try grow(to: max(want, o2 ? want : doubled, 4))
    }

    /// `try_reserve_exact`: grows to exactly `count + additional` if that is more.
    public mutating func reserveExact(_ additional: Int) throws(AllocError) {
        precondition(additional >= 0, "TryArray.reserveExact: negative count")
        let (want, overflow) = count.addingReportingOverflow(additional)
        if overflow { throw .noMemory }
        if want <= capacity { return }
        try grow(to: want)
    }

    // MARK: adding

    /// Appends within capacity; traps if full. After `reserve(n)`, n appends never allocate.
    public mutating func append(_ e: consuming Element) {
        precondition(count < capacity, "TryArray.append: full (reserve first)")
        // SAFETY: slot `count` is within capacity and uninitialised.
        unsafe (base! + count).initialize(to: e)
        count &+= 1
    }

    /// Grows if needed, fallibly.
    public mutating func tryAppend(_ e: consuming Element) throws(AllocError) {
        try reserve(1)
        append(e)
    }

    /// Inserts at `i` (0...count) within capacity, shifting the tail up.
    public mutating func insert(_ e: consuming Element, at i: Int) {
        precondition(i >= 0 && i <= count, "TryArray.insert: index out of range")
        precondition(count < capacity, "TryArray.insert: full (reserve first)")
        // SAFETY: slots i..<count are initialised and moved up one (overlap is allowed for
        // moveInitialize); slot i is then uninitialised and within capacity.
        unsafe (base! + i + 1).moveInitialize(from: base! + i, count: count - i)
        unsafe (base! + i).initialize(to: e)
        count &+= 1
    }

    // MARK: removing

    /// `Vec::pop`.
    public mutating func removeLast() -> Element? {
        if count == 0 { return nil }
        count &-= 1
        // SAFETY: slot `count` was the last initialised one; it is moved out.
        return unsafe (base! + count).move()
    }

    public mutating func remove(at i: Int) -> Element {
        precondition(i >= 0 && i < count, "TryArray.remove: index out of range")
        // SAFETY: slot i is initialised and moved out; the tail is moved down over the hole.
        let e = unsafe (base! + i).move()
        unsafe (base! + i).moveInitialize(from: base! + i + 1, count: count - i - 1)
        count &-= 1
        return e
    }

    /// `Vec::swap_remove`: the last element takes the removed one's place.
    public mutating func swapRemove(at i: Int) -> Element {
        precondition(i >= 0 && i < count, "TryArray.swapRemove: index out of range")
        // SAFETY: as `remove`; the last slot (if distinct) fills the hole.
        let e = unsafe (base! + i).move()
        if i != count - 1 { unsafe (base! + i).moveInitialize(from: base! + count - 1, count: 1) }
        count &-= 1
        return e
    }

    /// `Vec::retain` with the test inverted: removes the elements `p` accepts, keeping order.
    public mutating func removeAll(where p: (borrowing Element) -> Bool) {
        var write = 0
        var read = 0
        let n = count
        while read < n {
            // SAFETY: `read` is an initialised slot; `write <= read` is the next free slot.
            if unsafe p((base! + read).pointee) {
                unsafe (base! + read).deinitialize(count: 1)
            } else {
                if write != read { unsafe (base! + write).moveInitialize(from: base! + read, count: 1) }
                write &+= 1
            }
            read &+= 1
        }
        count = write
    }

    /// `Vec::truncate`.
    public mutating func truncate(to n: Int) {
        precondition(n >= 0, "TryArray.truncate: negative length")
        if n >= count { return }
        let old = count
        count = n
        // SAFETY: slots n..<old are initialised and no longer counted.
        unsafe (base! + n).deinitialize(count: old - n)
    }

    /// `Vec::clear`: keeps the capacity.
    public mutating func removeAll() { truncate(to: 0) }

    // MARK: access

    public var span: Span<Element> {
        @_lifetime(borrow self)
        get {
            guard let b = unsafe base else { return Span() }
            // SAFETY: 0..<count are initialised, and `self` is borrowed for the span's life.
            let s = unsafe Span(_unsafeStart: UnsafePointer(b), count: count)
            return unsafe _overrideLifetime(s, borrowing: self)
        }
    }

    public var mutableSpan: MutableSpan<Element> {
        @_lifetime(&self)
        mutating get {
            guard let b = unsafe base else { return MutableSpan() }
            // SAFETY: 0..<count are initialised, and `self` is exclusively borrowed.
            let s = unsafe MutableSpan(_unsafeStart: b, count: count)
            return unsafe _overrideLifetime(s, mutating: &self)
        }
    }

    public func withElement<R: ~Copyable, E: Error>(
        at i: Int, _ body: (borrowing Element) throws(E) -> R
    ) throws(E) -> R {
        precondition(i >= 0 && i < count, "TryArray.withElement: index out of range")
        // SAFETY: slot i is initialised and `self` is borrowed for the call.
        return try unsafe body((base! + i).pointee)
    }

    public mutating func updateElement<R: ~Copyable, E: Error>(
        at i: Int, _ body: (inout Element) throws(E) -> R
    ) throws(E) -> R {
        precondition(i >= 0 && i < count, "TryArray.updateElement: index out of range")
        // SAFETY: slot i is initialised and `self` is exclusively borrowed for the call.
        return try unsafe body(&(base! + i).pointee)
    }
}

extension TryArray where Element: ~Copyable {
    /// Moves out the value in an `Optional` slot, leaving `nil` (not `Vec`: for owners kept
    /// in optional slots, as COLLECTIONS.md §6 prescribes instead of swapping with a local).
    public mutating func take<W: ~Copyable>(at i: Int) -> W? where Element == W? {
        precondition(i >= 0 && i < count, "TryArray.take: index out of range")
        // SAFETY: slot i is initialised and `self` is exclusively borrowed.
        return unsafe (base! + i).pointee.take()
    }
}

extension TryArray where Element: Copyable {
    public subscript(i: Int) -> Element {
        get {
            precondition(i >= 0 && i < count, "TryArray: index out of range")
            // SAFETY: slot i is initialised.
            return unsafe (base! + i).pointee
        }
        set {
            precondition(i >= 0 && i < count, "TryArray: index out of range")
            // SAFETY: slot i is initialised; assignment drops the old value.
            unsafe (base! + i).pointee = newValue
        }
    }

    /// `try_reserve` then `extend_from_slice`.
    public mutating func append(copying s: Span<Element>) throws(AllocError) {
        try reserve(s.count)
        var i = 0
        while i < s.count {
            append(s[i])
            i &+= 1
        }
    }
}

extension TryArray: Equatable where Element: Equatable {
    /// Content equality, as `Vec`'s.
    public static func == (a: borrowing TryArray, b: borrowing TryArray) -> Bool {
        if a.count != b.count { return false }
        var i = 0
        while i < a.count {
            if a[i] != b[i] { return false }
            i &+= 1
        }
        return true
    }
}
