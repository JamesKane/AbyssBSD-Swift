---
slice: new/collections#1
state: ported
worker: main session (designed with the owner, docs/design/COLLECTIONS.md)
reviewer: port-reviewer (Fable), two cycles; cycle 2's one blocking fix applied as specified
cycles: 2
tests: 11 tests (model tests from a fixed seed, drop counting, exit tests for the bounds Rust rejects, a benchmark gated by ABYSS_BENCH)
---

New work, no Rust source. Deviations from BTreeMap/BTreeSet/VecDeque: a sorted array, not a
B-tree (an owner decision; benchmark in COLLECTIONS.md §5); access through borrowing closures
instead of iterators; `retain` becomes `removeAll(where:)` with the test inverted.
