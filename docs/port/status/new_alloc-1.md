---
slice: new/alloc#1
state: ported
worker: port-worker
reviewer: port-reviewer
cycles: 3
tests: 10 tests (model test from a fixed seed, drop counting, failure injection with positive and negative controls)
---

New work, no Rust source; the design is docs/design/ALLOC.md (ADR-0009).

Deviations from the design:
- No header-only C target (out of this slice's scope, and `@_extern` needs a non-accepted
  experimental feature). `posix_memalign` and `free` are bound with `@_silgen_name`, private to
  `Heap`, on the host as well as in Embedded (the same declarations; both take only pointer and
  integer arguments, so the registers match C's on amd64 and arm64). The two declarations are
  why `Heap` is annotated `@safe`.
- `Heap.allocate` raises the alignment to the pointer size itself.
- `take(at:)` is an extension `where Element == W?` (`W: ~Copyable`), as ALLOC.md §4 says "only for Optional elements".
- `TryArray: Equatable where Element: Equatable` works on 6.4.0 (a `~Copyable` conformance);
  the tests compare with `==` in a local, since `#expect` cannot take a `~Copyable` operand.
- `reserve` does not fall back to the exact size if doubling fails (as `Vec::try_reserve`).
- `Heap.allocate` returns nil (not a trap) for a bad alignment (as EINVAL); size 0 is nil by this
  module's own choice.
- No zero-sized-element path: Swift's stride is never 0 (`Void` has stride 1), so `TryArray<Void>` allocates like any other and can fail; ALLOC.md asks for nothing more.
- `TryArray.init(capacity:)` is exact (`Vec::try_with_capacity`).

Out of scope, done afterwards by the main session (design/deque-reserve): the `Deque` re-base
onto `TryArray` and `Deque.reserve(_:) throws(AllocError)` (ALLOC.md §4, last bullets) and its
failure tests, which touch `Collections`. The same change made `Heap.failAfter` per thread. 

Unsafe count: 28 code lines with the `unsafe` keyword, 29 occurrences (budget 30), each with a
`// SAFETY:` comment (`Heap.swift` 7, including `nonisolated(unsafe)`; `TryArray.swift` 21; most sit in
four private slot helpers). `_unsafeStart` is an initialiser label, not counted.

Tests not carried over: the two `Deque.reserve` tests of ALLOC.md §5 (above). The "only undefined
symbols are posix_memalign, free and mem*" check is the driver's, and `tools/dev embedded Alloc`
passes on both arches with no ARC (the client holds the aml-shaped recursive enum).

Notes for the reviewer: all tests live in one `.serialized` suite, because `Heap.failAfter` is a
global and swift-testing runs suites in parallel. 6.4.0 quirks hit: `x?.id` on a `~Copyable`
optional ("consumed more than once"), and `case .a(let x), .b(let x)` on a `~Copyable` enum is
not implemented (the client uses two cases).
