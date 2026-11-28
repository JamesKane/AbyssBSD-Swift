---
slice: new/shared#1
state: ported
worker: port-worker
reviewer: port-reviewer
cycles: 3
tests: 11 tests (lifetime patterns, equality, tryCopying failure injection with a negative control, 8-OS-thread (Foundation Thread) x 100 000 clone/drop stress, over-aligned element layout)
---

New work, no Rust source; the design is docs/design/SHARED.md (ADR-0009), started from the probe
in tools/probes/shared-array/.

Differences from the probe, as SHARED.md asks: no public `referenceCount` or `isIdentical`;
`Sendable` only where `Element: Sendable`; allocation through `Heap`; `init(tryCopying:)
throws(AllocError)` (the size computation is overflow-checked and also maps to `.noMemory`);
`init(copying:)` traps on out-of-memory. The live counter is `SharedDebug.live`, host only
(`#if !hasFeature(Embedded)`), updated relaxed.

Decisions:
- `clone` traps if the old count is not in `1...Int.max / 2` (as Arc's abort on overflow).
- A zero-length slice still allocates its header.
- The Embedded client (`EmbeddedClients/Shared/Interp.swift`) is aml-shaped: method deleted
  under its cursor, three field units sharing one connection, and a recursive `Object` enum
  through `Alloc.TryArray` (not `UniqueBox`). It holds no `unsafe`.
- Tests cannot use `#expect` on a `~Copyable` operand, so they bind results to locals first. The
  stress test shares the value through a `final class Holder: Sendable` because a task closure
  cannot capture a noncopyable. The suite is `.serialized` because `Heap.failAfter` and the live
  counter are globals.

Unsafe count: 17 `unsafe` keywords in code in SharedArray.swift (budget 20; slice-check does not
enforce it, counted with a comment-stripped `grep -o '\bunsafe\b'`), each with `// SAFETY:`.
`init(copying:)` delegates to `init(tryCopying:)`, and the former `make` is inlined into it.

Cycle 2: `.relaxed` orderings on the debug counter now carry comments. The stress test uses 8 real
threads. The over-alignment test uses a 16-byte-aligned element, because Swift rejects
`@_alignment` above 16, so the padding round-up in `offset` cannot be reached with alignment above
the header's size of 16; only the `max` in `alignment` is exercised.

Cycle 3: the stress test's threads now capture a `Slot` and release their Holder reference before
`done.signal()`, so live == 0 is deterministic (checked pinned with taskset). The over-alignment
test is renamed `maxAlignmentElementsAreAligned`.

Reviewer notes: (a) `Heap.failAfter` is a process global also driven by AllocTests, and
`.serialized` does not order suites against each other. Not fixable inside this slice (needs
cross-suite exclusion in `Alloc`'s tests or a lock in `Heap`); the comment now says so; route to
the main session. Resolved by the main session in design/deque-reserve: the budget is now per thread. (b) `~/Projects/OS/rust-to-swift-idioms/repro/RESULTS.md` line 15 (`p_attr`)
says `@_alignment(64)` compiles; on host 6.4.0 here it is rejected: "cannot increase alignment
above maximum alignment of 16". That file is outside this repo, so the conflict is noted here
for the owner rather than edited.
