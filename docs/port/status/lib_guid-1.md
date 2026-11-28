---
slice: lib/guid#1
state: review
worker: port-worker
cycles: 0
tests: 9 of 9 Rust tests ported
---

Deviations from Rust: all listed in the header comments of Guid.swift and V1.swift. In short:
`data4` is a big-endian `UInt64` (same equality, hash and order as `[u8; 8]`); `const fn parse`
and `must_parse` run at run time (a bad literal traps when built, not at compile time); no
`StaticString` overload of `parse` (it needs `unsafe`, ceiling is zero), so `parse` and `mustParse`
take `Span<UInt8>` plus host-only `String` overloads; `Display`/`Debug` are `Reportable`/
`DebugReportable`; `v1` is the namespace `V1`; the `random` closure is non-escaping and `generate`
fills an `inout MutableSpan<InlineArray<16, UInt8>>`; `Generator`'s derived `Debug` is dropped.
Wrapping arithmetic in `clock` and `generate` is kept with `&+ &*  &-`; every `as` is `truncatingIfNeeded`.
Tests not carried over: none.
Notes for the reviewer: callers wanting a Guid from a literal in Embedded code have only the `Span<UInt8>` form.
