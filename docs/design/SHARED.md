# Shared: Rust's `Arc<[T]>` for immutable plain data

New work (`new/shared`), decided with the owner on 2026-11-28 (ADR-0009). The module lives in
`Packages/abyss-support`, module `Shared`, tier lib, and is never linked into the loader. It depends
on `Alloc`. Fable proposed it, and its probe is reproduced in §5.

## 1. Scope

The type is for immutable, reference-counted slices of `BitwiseCopyable` elements: Rust's
`Arc<[T]>` / `Arc<[u8]>` where the code uses only `Arc::from`, `clone`, drop, deref to `&[T]` and
`==`. It excludes `Weak`, `make_mut`, `get_mut`, `ptr_eq`, `dyn` and general `Arc<T>`; those stay
with the kernel split (PORTING_SPEC §6).

## 2. API

```swift
@safe
public struct SharedArray<Element: BitwiseCopyable>: ~Copyable {
    public init(copying source: Span<Element>)                          // Arc::from(&[T]); traps on OOM
    public init(tryCopying source: Span<Element>) throws(AllocError)    // the same, through Heap
    public var count: Int { get }
    public var isEmpty: Bool { get }
    public var span: Span<Element> { @_lifetime(borrow self) get }      // Deref to &[T]
    public borrowing func clone() -> SharedArray                        // Arc::clone
    deinit                                                              // Arc::drop
}
extension SharedArray: @unchecked Sendable where Element: Sendable {}   // Arc<[T]>: Send + Sync
extension SharedArray where Element: Equatable {
    public static func == (a: borrowing SharedArray, b: borrowing SharedArray) -> Bool   // content
}
extension Optional where Wrapped: ~Copyable {
    public borrowing func clone<E>() -> SharedArray<E>? where Wrapped == SharedArray<E>  // Option<Arc>::clone
}
public typealias SharedBytes = SharedArray<UInt8>
```

There is no `referenceCount` or `isIdentical` in the API. Tests read a host-only
`#if !hasFeature(Embedded)` live-allocation counter.

## 3. Layout and orderings

- **Layout.** One block: a header `{ strong: Atomic<Int>, count: Int }`, padding to
  `MemoryLayout<Element>.alignment`, then `count` elements. A zero-length slice still allocates its
  header, as `Arc<[T]>` does.
- **`clone`.** `wrappingAdd(1, ordering: .relaxed)`, as `Arc::clone`: a new reference comes from a
  live one. It traps if the old count is above `Int.max / 2`, as Arc aborts on overflow.
- **`deinit`.** `wrappingSubtract(1, ordering: .releasing)`, so this holder's uses happen-before
  the free. If it was the last reference, an `.acquiring` load on the same atomic (Arc's `acquire!`)
  makes every other holder's uses visible; then the block is freed through `Heap.deallocate`.
- **The `unsafe` budget is 20**, each with `// SAFETY:`. Clients write none.

## 4. Porting rules (PORTING_SPEC §4.4)

| Rust | Swift |
|---|---|
| `Arc<[u8]>`, `Arc<[T]>` of plain data | `SharedBytes`, `SharedArray<T>` |
| `Arc::from(slice)` / `.into()` | `SharedArray(copying: span)`; `try SharedArray(tryCopying:)` where Rust used a fallible path |
| `a.clone()`, `Option<Arc<_>>::clone` | `a.clone()`, `opt.clone()` |
| `&*a`, `a.as_ref()`, `opt.as_deref()` | `a.span`; `switch opt { case .some(let a): … a.span … }` |
| a struct holding one | that struct becomes `~Copyable` with `clone()` |

These are 6.4.0 hazards found by the probe:
- `if let x = optionalHandle` and `if case .x(let h) = borrowedValue` consume the value. Use
  `switch`, or `Optional.clone()`.
- `switch (a, b)` over two noncopyable values is rejected. Nest the switches.

## 5. Tests (the gate)

- **Lifetime.** The live count is 1 after the first holder and stays 1 across clones. It reaches 0
  only when the last holder drops, through every holder pattern `lib/aml` uses: a method whose node
  is deleted while its cursor still reads, and three field units sharing one connection freed with
  the method's temporaries.
- **Equality** compares content; an empty slice is supported.
- **`init(tryCopying:)`** under `Heap.failAfter(0)` throws `.noMemory` and leaks nothing.
- **Concurrency stress** (host): 8 threads × 100 000 clone/drop pairs on one value. It must end with
  a live count of 0, and a debug run must report no double free.
- **Embedded.** `EmbeddedClients/Shared/…` with the `aml`-shaped recursive graph. `tools/dev
  embedded Shared` passes on both arches with no ARC and no atomic libcalls.

Fable's probe, kept in `tools/probes/shared-array/`, compiled under the driver's flags on both
triples. Its linked image's only undefined symbols were `posix_memalign` and `free` (and `memcpy`
on arm64). The host run had a live count of 0 at `-Onone` and `-O`.
