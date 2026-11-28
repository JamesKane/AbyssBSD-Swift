# Golden vectors for Guid::v1

`v1-vectors.tsv` is what the AbyssBSD-Rust baseline (9a63d8e, `lib/guid/src/v1.rs`) produced:
one line per `name, 16 raw uuid bytes as lowercase hex` (the little-endian host's byte order,
so the tests using them run only on little-endian hosts). 12 lines.

**Provenance.** The worker that ported this slice wrote these values without running Rust
(the cycle-3 reviewer derived them by hand from v1.rs, and they matched). On 2026-11-28 the
main session ran the generator below against the baseline crate, and its output is
byte-identical to this file, so the vectors are Rust's. Re-run it to check: put the program
in an empty crate whose Cargo.toml depends on
`guid = { path = "<repo>/.build/rust-baseline/9a63d8e/lib/guid" }`.

The generator prints `name\thex` for the last uuid of each scenario. Every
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

```rust
// Regenerates Tests/GuidTests/Fixtures/v1-vectors.tsv from the baseline guid crate, following
// the scenarios its README lists. Prints name\thex of the last uuid of each step.
use guid::v1::Generator;
fn hex(u: &[u8; 16]) -> String { u.iter().map(|b| format!("{b:02x}")).collect() }
fn mac(i: u8) -> [u8; 6] { [0x10, 0, 0, 0, 0, i] }
fn make(g: &mut Generator, t: u64, r: &mut impl FnMut() -> u32, n: usize) -> Vec<[u8; 16]> {
    let mut out = vec![[0u8; 16]; n];
    g.generate(t, r, &mut out);
    out
}
fn main() {
    let mut r = || 0x1234_5678u32;
    let mut g = Generator::new();
    make(&mut g, 100, &mut r, 0);
    println!("empty-batch-then-one\t{}", hex(&make(&mut g, 100, &mut r, 1)[0]));
    let mut g = Generator::new();
    make(&mut g, 0, &mut r, 0);
    println!("time0-empty-then-5\t{}", hex(&make(&mut g, 5, &mut r, 1)[0]));
    let mut g = Generator::new();
    let mut r2 = || 0x3fffu32;
    for i in 1..=3 { println!("seq-wrap-{i}\t{}", hex(&make(&mut g, 1000, &mut r2, 1)[0])); }
    let mut g = Generator::new();
    for (i, u) in make(&mut g, (1u64 << 60) - 1, &mut r, 3).iter().enumerate() { println!("clock-wrap-{i}\t{}", hex(u)); }
    let mut g = Generator::new();
    println!("madeup-first\t{}", hex(&make(&mut g, 1000, &mut r, 1)[0]));
    for i in 1..=3 { g.ether_add(mac(i)).unwrap(); }
    println!("madeup-after-three-adds\t{}", hex(&make(&mut g, 2000, &mut r, 1)[0]));
    for i in 1..=3 { g.ether_del(mac(i)).unwrap(); }
    for i in 1..=2 { println!("madeup-back-{i}\t{}", hex(&make(&mut g, 3000, &mut r, 1)[0])); }
}
```
