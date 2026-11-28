---
slice: new/fmt#1
state: ported
worker: main session (designed with the owner, docs/design/FMT.md)
reviewer: port-reviewer (Fable), two cycles; cycle 2's one blocking fix applied as specified
cycles: 2
tests: 13 tests, including 3,078 golden vectors from Rust's format!
---

New work, no Rust source. Deviations from core::fmt: derived Debug is hand-written
(`Reportable`), messages are fixed-capacity and truncate with "…" (never for ABI-visible text),
and formats are typed (`IntFormat`) rather than spec strings. All owner decisions, FMT.md §4.
