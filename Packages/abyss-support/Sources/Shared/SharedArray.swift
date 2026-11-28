// SPDX-License-Identifier: BSD-2-Clause
// New: Rust's `Arc<[T]>` for immutable plain data (docs/design/SHARED.md, ADR-0009).
// One allocation: a header { strong, count }, padding to the element alignment, then the elements.
import Alloc
import Synchronization

@usableFromInline
struct SharedHeader: ~Copyable {
    let strong: Atomic<Int>
    let count: Int
    init(count: Int) { strong = Atomic(1); self.count = count }
}

#if !hasFeature(Embedded)
/// Tests only (host): the number of live allocations. Not part of the API the port uses.
public enum SharedDebug {
    static let counter = Atomic<Int>(0)
    // Relaxed: a test-only tally, read after the threads under test have been joined.
    public static var live: Int { counter.load(ordering: .relaxed) }
}
#endif

@safe
public struct SharedArray<Element: BitwiseCopyable>: ~Copyable {
    private let header: UnsafeMutablePointer<SharedHeader>

    private static var offset: Int {
        let a = MemoryLayout<Element>.alignment
        return (MemoryLayout<SharedHeader>.size + a - 1) & ~(a - 1)
    }
    private static var alignment: Int {
        max(MemoryLayout<SharedHeader>.alignment, MemoryLayout<Element>.alignment)
    }

    /// `Arc::from(&[T])`: one allocation, the elements copied in. Traps on out-of-memory, as Rust's
    /// infallible allocation aborts.
    public init(copying source: Span<Element>) {
        do { try self.init(tryCopying: source) } catch { preconditionFailure("SharedArray: out of memory") }
    }

    /// The same through `Heap`, for code that Rust wrote with a fallible path. Allocates and fills
    /// one block, or throws when the size overflows or `Heap` fails.
    public init(tryCopying source: Span<Element>) throws(AllocError) {
        let (body, o1) = source.count.multipliedReportingOverflow(by: MemoryLayout<Element>.stride)
        let (bytes, o2) = Self.offset.addingReportingOverflow(body)
        if o1 || o2 { throw AllocError.noMemory }
        // SAFETY: `Heap.allocate` returns a fresh block of `bytes` bytes or nil.
        guard let raw = unsafe Heap.allocate(byteCount: bytes, alignment: Self.alignment) else {
            throw AllocError.noMemory
        }
        // SAFETY: a fresh block, large and aligned enough for the header and `count` elements.
        let h = unsafe raw.bindMemory(to: SharedHeader.self, capacity: 1)
        // SAFETY: `h` is uninitialised storage for one header.
        unsafe h.initialize(to: SharedHeader(count: source.count))
        // SAFETY: the elements start at `offset`, inside the block, aligned for Element.
        let e = unsafe (raw + Self.offset).bindMemory(to: Element.self, capacity: source.count)
        var i = 0
        while i < source.count {
            // SAFETY: slot `i` is within the block and uninitialised.
            unsafe (e + i).initialize(to: source[i])
            i &+= 1
        }
        #if !hasFeature(Embedded)
        // Relaxed: a test-only tally; no other memory is published through it.
        SharedDebug.counter.wrappingAdd(1, ordering: .relaxed)
        #endif
        // SAFETY: the block is fully initialised and this handle owns its one counted reference.
        unsafe header = h
    }

    // SAFETY: the caller hands over one counted reference to the live block `h`.
    private init(adopting h: UnsafeMutablePointer<SharedHeader>) { unsafe header = h }

    public var count: Int {
        // SAFETY: `header` is live while any handle is.
        unsafe header.pointee.count
    }

    public var isEmpty: Bool { count == 0 }

    /// Deref to `&[T]`.
    public var span: Span<Element> {
        @_lifetime(borrow self)
        get {
            // SAFETY: the elements are initialised, never written again, and live while this handle is.
            let p = unsafe (UnsafeRawPointer(header) + Self.offset).assumingMemoryBound(to: Element.self)
            // SAFETY: `count` elements start at `p`, inside the block.
            let s = unsafe Span(_unsafeStart: p, count: header.pointee.count)
            // SAFETY: the span borrows from `self`, whose block it points into.
            return unsafe _overrideLifetime(s, borrowing: self)
        }
    }

    /// `Arc::clone`.
    public borrowing func clone() -> SharedArray {
        // Relaxed, as Arc::clone: a new reference is made from a live one, so the count is above zero.
        // SAFETY: `header` is live while this handle is.
        let old = unsafe header.pointee.strong.wrappingAdd(1, ordering: .relaxed).oldValue
        // As Arc: more than Int.max / 2 references is a leak-driven overflow; stop.
        precondition(old > 0 && old <= Int.max / 2, "SharedArray: reference count overflow")
        // SAFETY: the add above made a new counted reference, which the new handle adopts.
        return unsafe SharedArray(adopting: header)
    }

    deinit {
        // Releasing, as Arc::drop: the decrement publishes this holder's uses to whoever frees.
        // SAFETY: `header` is live until the last holder frees it.
        if unsafe header.pointee.strong.wrappingSubtract(1, ordering: .releasing).oldValue != 1 { return }
        // Acquiring load, as Arc's `acquire!`: every other holder's uses are visible before the free.
        // SAFETY: the last reference; the header is still live.
        _ = unsafe header.pointee.strong.load(ordering: .acquiring)
        #if !hasFeature(Embedded)
        // Relaxed: a test-only tally; no other memory is published through it.
        SharedDebug.counter.wrappingSubtract(1, ordering: .relaxed)
        #endif
        // SAFETY: the last reference, so nothing can reach the block.
        unsafe header.deinitialize(count: 1)
        // SAFETY: `header` is the pointer `Heap.allocate` returned.
        unsafe Heap.deallocate(UnsafeMutableRawPointer(header))
    }
}

// SAFETY: the elements are immutable after construction and the count is atomic: `Arc<[T]>` is
// Send + Sync when `T` is.
extension SharedArray: @unchecked Sendable where Element: Sendable {}

extension SharedArray where Element: Equatable {
    public static func == (a: borrowing SharedArray, b: borrowing SharedArray) -> Bool {
        let x = a.span, y = b.span
        if x.count != y.count { return false }
        var i = 0
        while i < x.count {
            if x[i] != y[i] { return false }
            i &+= 1
        }
        return true
    }
}

extension Optional where Wrapped: ~Copyable {
    /// `Option<Arc<[T]>>::clone`.
    public borrowing func clone<E>() -> SharedArray<E>? where Wrapped == SharedArray<E> {
        switch self {
        case .none: return nil
        case .some(let x): return x.clone()
        }
    }
}

public typealias SharedBytes = SharedArray<UInt8>
