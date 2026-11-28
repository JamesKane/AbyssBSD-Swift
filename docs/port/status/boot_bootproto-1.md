---
slice: boot/bootproto#1
state: review
worker: port-worker
cycles: 0
tests: 4 of 4 Rust tests ported
---

Deviations from Rust: listed in the header comments of BootProto.swift and Layout.swift. The
main ones: `repr(C)` layouts become ordinary Swift layouts, so `Header.current.size` is
`MemoryLayout<BootInfo>.size`; the `const _` assertions are tests; `MemoryRegion.range` wraps
as Rust's release build does; `HandoffError` has a `DebugReportable` and nothing else does.
Tests not carried over: none (the const assertions are extra tests).
Notes for the reviewer: layout is not Rust's, by design (no C-header exemplar yet).
