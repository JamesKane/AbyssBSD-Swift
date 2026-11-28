---
slice: boot/bootproto#1
state: ported
worker: port-worker
reviewer: port-reviewer
cycles: 2
tests: 4 of 4 Rust tests ported
---

Deviations from Rust: listed in the header comments of BootProto.swift and Layout.swift. The
main ones: `repr(C)` layouts become ordinary Swift layouts, so `Header.current.size` is
`MemoryLayout<BootInfo>.stride`; the `const _` assertions are tests; `MemoryRegion.range` wraps
as Rust's release build does; derived `Debug` is not carried over (nothing formats it); the handoff types are `@frozen` and `BitwiseCopyable`; `@_exported import Addr` re-exports all of Addr.
Tests not carried over: none (the const assertions are extra tests).
Notes for the reviewer: layout is not Rust's, by design (no C-header exemplar yet).
