// SPDX-License-Identifier: BSD-2-Clause
// New: the fallible allocation primitive (docs/design/ALLOC.md §2, ADR-0009).
//
// `posix_memalign` reports failure honestly and never traps, so `Heap.allocate` returns an
// optional. The stdlib's own growth (`UniqueArray`) cannot do that: in Embedded its weak
// `swift_slowAlloc` ignores the return code (tools/probes/alloc-failure/).
//
// Deviation from ALLOC.md §4: no header-only C target (a C target is outside this module's
// scope). `posix_memalign` and `free` are bound with `@_silgen_name`, private to this file.
// That works because both take only pointer and integer arguments, which Swift's calling
// convention passes in the same registers as C's on amd64 and arm64 (checked under the
// driver's Embedded flags). The host build uses the same two declarations.

#if !hasFeature(Embedded)
#if canImport(Glibc)
import Glibc  // pthread keys, for the host-only failure injection
#elseif canImport(Darwin)
import Darwin
#endif
#endif

@_silgen_name("posix_memalign")
private func c_posix_memalign(
    _ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ alignment: Int, _ size: Int
) -> Int32

@_silgen_name("free")
private func c_free(_ p: UnsafeMutableRawPointer?)

public enum AllocError: Error, Equatable {
    case noMemory
}

@safe
public enum Heap {
    #if !hasFeature(Embedded)
    /// The failure budget, per thread: n + 1 stored as the slot's bit pattern, 0 for none.
    /// Per thread because swift-testing runs suites in parallel in one process, and a
    /// process-wide budget set by one suite would fail another suite's allocations.
    private static let budgetKey: pthread_key_t = {
        var k = pthread_key_t()
        // SAFETY: `k` is a valid local; no destructor, the slot holds no pointer.
        let rc = unsafe pthread_key_create(&k, nil)
        precondition(rc == 0, "Heap: pthread_key_create failed")
        return k
    }()

    /// Tests: fail this thread's allocations after `n` more succeed (nil = never). Host only.
    /// Other threads are not affected, so a test that injects failures needs no exclusion
    /// from tests running in parallel.
    public static func failAfter(_ n: Int?) {
        let v = n.map { max($0, 0) + 1 } ?? 0
        // SAFETY: the slot holds an integer bit pattern that is never dereferenced.
        _ = unsafe pthread_setspecific(budgetKey, UnsafeRawPointer(bitPattern: v))
    }

    /// Consumes one allocation from this thread's budget; false if the allocation must fail.
    private static func spendBudget() -> Bool {
        // SAFETY: as failAfter: the slot is read as an integer, never dereferenced.
        let v = Int(bitPattern: unsafe pthread_getspecific(budgetKey))
        if v == 0 { return true }
        if v == 1 { return false }
        failAfter(v - 2)
        return true
    }
    #endif

    /// `posix_memalign`, or nil. The one fallible allocation primitive (ADR-0009).
    /// `alignment` is raised to the pointer size, which `posix_memalign` requires, and must
    /// be a power of two, else nil (as `posix_memalign` returns EINVAL). `byteCount <= 0` also
    /// returns nil: this module's choice (POSIX leaves size 0 implementation-defined), so a
    /// caller need not check these first.
    public static func allocate(byteCount: Int, alignment: Int) -> UnsafeMutableRawPointer? {
        // A bad request is a failure, not a trap.
        if byteCount <= 0 || alignment <= 0 || alignment & (alignment - 1) != 0 { return nil }
        #if !hasFeature(Embedded)
        if !spendBudget() { return nil }
        #endif
        let align = max(alignment, MemoryLayout<Int>.size)
        var out: UnsafeMutableRawPointer? = nil
        // SAFETY: `out` is a valid local the callee writes; the C function reads nothing else.
        let rc = unsafe c_posix_memalign(&out, align, byteCount)
        // SAFETY: `out` was written by the successful call above and is read only on rc == 0.
        return rc == 0 ? unsafe out : nil
    }

    public static func deallocate(_ p: UnsafeMutableRawPointer) {
        // SAFETY: the caller passes a pointer `allocate` returned and has not freed.
        unsafe c_free(p)
    }
}
