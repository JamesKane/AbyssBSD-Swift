# Golden vectors for Guid::v1

`v1-vectors.tsv` is what the AbyssBSD-Rust baseline (9a63d8e, `lib/guid/src/v1.rs`) produced:
one line per `name, 16 raw uuid bytes as lowercase hex` (the little-endian host's byte order,
so the tests using them run only on little-endian hosts). 12 lines.

They were made by a throwaway Cargo program (not committed: no Rust in this tree) that depends
on the baseline `guid` crate and prints `name\thex` for the last uuid of each scenario. Every
call uses `random = || 0x1234_5678` unless noted, and a fresh `Generator::new()` per scenario
group. `gen(t, n)` is `generator.generate(t, random, &mut [Uuid; n])`; `mac(i)` is `10:00:00:00:00:i`.

- empty-batch-then-one: `gen(100, 0)`, then `gen(100, 1)`.
- time0-empty-then-5: `gen(0, 0)`, then `gen(5, 1)`.
- seq-wrap-1..3: random = `|| 0x3fff`; `gen(1000, 1)` three times.
- clock-wrap-0..2: `gen((1 << 60) - 1, 3)`; the three uuids.
- madeup-first: `gen(1000, 1)`.
- madeup-after-three-adds: after the above, `ether_add(mac(1..=3))`, then `gen(2000, 1)`.
- madeup-back-1, -2: then `ether_del(mac(1..=3))`, `gen(3000, 1)` twice.

The fourth-slot replacement scenario (made-up node, four adds, a fifth is `Full`, then
`gen(4000, 1)` has node `mac(1)`) is asserted directly in the test, not by a vector.
