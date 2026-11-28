# Alloc: fallible allocation for Embedded code

New work (`new/alloc`), decided with the owner on 2026-11-28 (ADR-0009). The module lives in
`Packages/abyss-support`, module `Alloc`, tier lib, and is never linked into the loader.

## 1. Why

The baseline has 44 `try_reserve`/`try_reserve_exact` calls that turn allocation failure into
`ENOMEM` or `Error::NoMemory`: 39 on `Vec`, 3 on `VecDeque` and 2 in `lib/aml`'s interpreter.
PORTING_SPEC §4.4 says to never trap on allocation in kernel code. 6.4.0's `UniqueArray` cannot do
that:
- **Its growth can't fail.** It grows through stdlib-internal `_RigidArray.setCapacity` →
  `UnsafeMutableBufferPointer.allocate` → `swift_slowAlloc`, and nothing in that path reports
  failure.
- **No public API adopts foreign storage.**
- **In Embedded the weak `swift_slowAlloc` hands back null** when `posix_memalign` fails
  (`tools/probes/alloc-failure/`).

## 2. API

```swift
public enum AllocError: Error, Equatable { case noMemory }

public enum Heap {
    /// `posix_memalign`, or nil. The one fallible allocation primitive (ADR-0009).
    public static func allocate(byteCount: Int, alignment: Int) -> UnsafeMutableRawPointer?
    public static func deallocate(_ p: UnsafeMutableRawPointer)
    #if !hasFeature(Embedded)
    /// Tests: fail the allocation after `n` more succeed (nil = never). Host only.
    public static func failAfter(_ n: Int?)
    #endif
}

public struct TryArray<Element: ~Copyable>: ~Copyable {
    public init()
    public init(capacity: Int) throws(AllocError)            // Vec::try_with_capacity (exact)
    public var count: Int { get }
    public var capacity: Int { get }
    public var isEmpty: Bool { get }

    public mutating func reserve(_ additional: Int) throws(AllocError)       // try_reserve (amortised)
    public mutating func reserveExact(_ additional: Int) throws(AllocError)  // try_reserve_exact
    /// Appends within capacity; traps if full. After `reserve(n)`, n appends never allocate.
    public mutating func append(_ e: consuming Element)
    /// Grows if needed, fallibly.
    public mutating func tryAppend(_ e: consuming Element) throws(AllocError)
    public mutating func insert(_ e: consuming Element, at i: Int)            // within capacity
    public mutating func removeLast() -> Element?                             // Vec::pop
    public mutating func remove(at i: Int) -> Element
    public mutating func swapRemove(at i: Int) -> Element
    public mutating func removeAll(where p: (borrowing Element) -> Bool)      // retain, inverted
    public mutating func truncate(to n: Int)
    public mutating func removeAll()                                          // clear, keeps capacity

    public var span: Span<Element> { get }                                    // &v[..]
    public var mutableSpan: MutableSpan<Element> { mutating get }             // &mut v[..]
    public func withElement<R: ~Copyable, E: Error>(at i: Int, _ body: (borrowing Element) throws(E) -> R) throws(E) -> R
    public mutating func updateElement<R: ~Copyable, E: Error>(at i: Int, _ body: (inout Element) throws(E) -> R) throws(E) -> R
    public mutating func take(at i: Int) -> Element where Element: ~Copyable  // only for Optional elements; see §4
}
extension TryArray where Element: Copyable {
    public subscript(i: Int) -> Element { get set }
    public mutating func append(copying s: Span<Element>) throws(AllocError)  // try_reserve + extend_from_slice
}
extension TryArray: Equatable where Element: Equatable { … }                  // content equality, as Vec
```

`span` and `mutableSpan` follow the stdlib's `@_lifetime` spellings, as `UniqueArray`'s do.
Growth policy:
- **`reserve`** doubles the capacity (minimum 4), as `Vec` amortises.
- **`reserveExact`** grows to exactly `count + additional`.
- **Failure** leaves `count`, `capacity` and the contents unchanged.

## 3. Rules for porters (PORTING_SPEC §4.4)

- A Rust `Vec` that is ever `try_reserve`d is a `TryArray` for its whole life. A `Vec` that is
  never fallibly grown stays a `UniqueArray`.
- Port `v.try_reserve(n).map_err(|_| E)?; v.push(x)` as
  `do { try v.reserve(n) } catch { throw E }; v.append(x)`. A bare `push` with no reserve before it,
  in Rust's infallible style, is `tryAppend` only if Rust's code was fallible there. Otherwise use
  `append` after a `reserve` that the Rust code also has, and keep Rust's shape.
- `VecDeque::try_reserve` is `Deque.reserve(_:) throws(AllocError)`, added with this work.

## 4. Implementation

- **Storage.** `TryArray` owns a `UnsafeMutablePointer<Element>?`, a `count` and a `capacity`.
  Growth allocates through `Heap.allocate`, moves the elements (`moveInitialize`) and frees the old
  block. `deinit` deinitialises `count` elements and frees.
- **The `unsafe` budget is 30**, all in this module, each with `// SAFETY:`. Zero `unsafe` leaks
  into the API: no pointer is public.
- **Binding `posix_memalign` and `free`.**
  - **Embedded:** a header-only C target with the two declarations, whose header says why it isn't
    Swift (ADR-0003: Swift cannot import a C function without a declaration).
  - **Host:** the same header resolves to libc.
- **Alignment.** Pass `max(MemoryLayout<Element>.alignment, MemoryLayout<UnsafeRawPointer>.size)`,
  since `posix_memalign` needs a power of two that is at least `sizeof(void *)`.
- **Failure injection.** A host-only budget kept per thread (a `pthread` key), so a test that
  injects failures does not fail the allocations of suites running in parallel with it.
- **`Deque`.** Re-base its ring buffer from `UniqueArray<Element?>` onto `TryArray<Element?>` and add
  `reserve(_:) throws(AllocError)`. Its existing API and tests must not change, and Collections
  keeps zero `unsafe`.
- **Avoid the 6.4 shapes** in COLLECTIONS.md §6. No generic swap with a local: use `take()` and
  assignment.

## 5. Tests (the gate)

- **Model tests** against Swift's `Array` from a fixed seed: append, insert, remove, swapRemove,
  truncate, removeAll(where:), reserve and reserveExact.
- **A drop counter** (a `~Copyable` element whose `deinit` counts): nothing leaks or drops twice
  across growth, removal, truncation, a failed reserve, or the array's own `deinit`.
- **Failure injection.**
  - A failing `reserve` and `reserveExact` throw `.noMemory` and leave count, capacity, contents
    and live count unchanged.
  - After a successful `reserve(n)`, with `failAfter(0)`, n `append`s succeed (no allocation).
  - The negative control: without the reserve, `tryAppend` then throws.
- **`Deque.reserve`**, the same failure tests.
- **Embedded.** `EmbeddedClients/Alloc/…` exports `@c` functions. `tools/dev embedded Alloc
  Collections` passes on both arches with no ARC, and the only undefined symbols are
  `posix_memalign`, `free` and `mem*`.
- **Compile memory.** The client includes an `aml`-shaped recursive `~Copyable` enum through
  `TryArray`. A probe on 2026-11-28 compiled that shape in 0.16 s and 136 MB on both triples.
  The same shape through `UniqueBox` needs more than 8 GB (`lib/aml#1`).
