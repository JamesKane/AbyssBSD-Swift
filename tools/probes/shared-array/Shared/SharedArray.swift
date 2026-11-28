// SPDX-License-Identifier: BSD-2-Clause
// Probe: an Arc<[T]> for T: BitwiseCopyable. One allocation: header (atomic count, length), then elements.
import Synchronization

@usableFromInline
struct SharedHeader: ~Copyable {
    let strong: Atomic<Int>
    let count: Int
    init(count: Int) { strong = Atomic(1); self.count = count }
}

/// Probe-only instrumentation: live allocations.
public let sharedLive = Atomic<Int>(0)

@safe
public struct SharedArray<Element: BitwiseCopyable>: ~Copyable, @unchecked Sendable {
    private let header: UnsafeMutablePointer<SharedHeader>

    private static var offset: Int {
        let a = MemoryLayout<Element>.alignment
        return (MemoryLayout<SharedHeader>.size + a - 1) & ~(a - 1)
    }
    private static var alignment: Int {
        max(MemoryLayout<SharedHeader>.alignment, MemoryLayout<Element>.alignment)
    }

    /// `Arc::from(&[T])`: one allocation, the elements copied in.
    public init(copying source: Span<Element>) {
        let bytes = Self.offset + source.count * MemoryLayout<Element>.stride
        // SAFETY: a fresh allocation, large and aligned enough for the header and `count` elements.
        let raw = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: Self.alignment)
        let h = unsafe raw.bindMemory(to: SharedHeader.self, capacity: 1)
        unsafe h.initialize(to: SharedHeader(count: source.count))
        let e = unsafe (raw + Self.offset).bindMemory(to: Element.self, capacity: source.count)
        var i = 0
        while i < source.count {
            unsafe (e + i).initialize(to: source[i])
            i &+= 1
        }
        unsafe header = h
        sharedLive.wrappingAdd(1, ordering: .relaxed)
    }

    public var count: Int {
        // SAFETY: `header` is live while any handle is.
        unsafe header.pointee.count
    }

    public var span: Span<Element> {
        @_lifetime(borrow self)
        get {
            // SAFETY: the elements are initialised, never written again, and live while this handle is.
            let p = unsafe (UnsafeRawPointer(header) + Self.offset).assumingMemoryBound(to: Element.self)
            let s = unsafe Span(_unsafeStart: p, count: header.pointee.count)
            return unsafe _overrideLifetime(s, borrowing: self)
        }
    }

    /// `Arc::clone`.
    public borrowing func clone() -> SharedArray {
        // Relaxed, as Arc::clone: a new reference is made from an existing one, which keeps the count above zero.
        let old = unsafe header.pointee.strong.wrappingAdd(1, ordering: .relaxed).oldValue
        // As Arc: more than Int.max references is a leak-driven overflow; stop.
        precondition(old > 0 && old < Int.max / 2, "SharedArray: reference count overflow")
        return unsafe SharedArray(adopting: header)
    }

    private init(adopting h: UnsafeMutablePointer<SharedHeader>) { unsafe header = h }

    /// `Arc::strong_count` (tests).
    public var referenceCount: Int { unsafe header.pointee.strong.load(ordering: .relaxed) }

    /// `Arc::ptr_eq`.
    public func isIdentical(to other: borrowing SharedArray) -> Bool { unsafe header == other.header }

    deinit {
        // Release, as Arc::drop: the decrement publishes this thread's uses to whoever frees.
        if unsafe header.pointee.strong.wrappingSubtract(1, ordering: .releasing).oldValue != 1 { return }
        // Acquire fence, as Arc::drop: see every other thread's uses before freeing.
        _ = unsafe header.pointee.strong.load(ordering: .acquiring)
        sharedLive.wrappingSubtract(1, ordering: .relaxed)
        // SAFETY: the last reference; nothing can reach the allocation.
        unsafe header.deinitialize(count: 1)
        unsafe UnsafeMutableRawPointer(header).deallocate()
    }
}

extension SharedArray where Element: Equatable {
    public static func == (a: borrowing SharedArray, b: borrowing SharedArray) -> Bool {
        let x = a.span, y = b.span
        if x.count != y.count { return false }
        var i = 0
        while i < x.count { if x[i] != y[i] { return false }; i &+= 1 }
        return true
    }
}

extension Optional where Wrapped: ~Copyable {
    /// `Option<Arc<[T]>>::clone`.
    public borrowing func clone<Element>() -> SharedArray<Element>? where Wrapped == SharedArray<Element> {
        switch self {
        case .none: return nil
        case .some(let x): return x.clone()
        }
    }
}

public typealias SharedBytes = SharedArray<UInt8>
