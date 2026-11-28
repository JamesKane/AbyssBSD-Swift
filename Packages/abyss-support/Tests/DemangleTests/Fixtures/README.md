# Golden vectors for Demangle

Both files were produced by the AbyssBSD-Rust baseline (9a63d8e) and the Rust 1.99.0
toolchain installed on the porting machine. The worker that ported this slice ran the two
generators below (scratch Cargo programs outside the repository; no Rust is committed) and
copied their output here unchanged. Re-run either to check: put the program in an empty
crate (`[workspace]` in its Cargo.toml so it does not join another) and run it.

## escape-debug.tsv

`R\t<first>\t<last>` lines (hex): the ranges of code points from U+0080 up that
`char::escape_debug` writes as `\u{...}`, which become `escapedRanges` in
`Sources/Demangle/EscapeTable.swift` (a test compares them pair by pair). `S\t<hex>\t<text>`
lines: what `escape_debug` printed for a sample of code points (every range boundary and its
neighbours, and a stride through the whole space), which the Swift escape writer must match.
`RANGES\t907` is the number of ranges. Cargo.toml has no dependencies.

Generator, `src/main.rs`:

```rust
// Prints the ranges of code points >= 0x80 that char::escape_debug writes as \u{..}
// (not printable, or grapheme-extending), then sampled escape_debug outputs.
fn escapes(c: char) -> bool {
    let mut it = c.escape_debug();
    it.next() == Some('\\') && it.next() == Some('u')
}

fn main() {
    let mut ranges: Vec<(u32, u32)> = Vec::new();
    for v in 0x80u32..=0x10FFFF {
        let esc = match char::from_u32(v) {
            Some(c) => escapes(c),
            None => true,
        };
        if esc {
            match ranges.last_mut() {
                Some(r) if r.1 + 1 == v => r.1 = v,
                _ => ranges.push((v, v)),
            }
        }
    }
    println!("RANGES\t{}", ranges.len());
    for (a, b) in &ranges {
        println!("R\t{:x}\t{:x}", a, b);
    }
    // Samples: every range boundary and its neighbours, plus a stride through the space.
    let mut pts: Vec<u32> = Vec::new();
    for (a, b) in &ranges {
        for d in [-1i64, 0, 1] {
            pts.push((*a as i64 + d) as u32);
            pts.push((*b as i64 + d) as u32);
        }
    }
    let mut v = 0x80u32;
    while v <= 0x10FFFF {
        pts.push(v);
        v += 4001;
    }
    pts.sort();
    pts.dedup();
    for v in pts {
        if let Some(c) = char::from_u32(v) {
            let a: String = c.escape_debug().collect();
            println!("S\t{:x}\t{}", v, a);
        }
    }
}
```

## demangle-golden.tsv

What the baseline `demangle` crate printed, as hex of the output bytes, for inputs that the
Rust tests only check for length: `C\t<symbol>\t<end>\t<out>` is symbol number `<symbol>`
(0-based, in the order of `all_vectors()` in the baseline's `src/tests.rs`) cut to `<end>`
bytes; `X\t<input>\t<out>` is one of the hand-picked edge cases listed in the generator
(constants, escapes, ABIs, `$u..$`, invalid UTF-8), then every ASCII character as a string
constant and as a char constant; `M\t<k>\t<input>\t<out>` is every 15th input of `random_mutations_are_handled`;
`B\t<k>\t<input>\t<out>` is every 100th of `random_bytes_are_handled`. The Swift tests rebuild
the same inputs (the xorshift generator is ported) and compare the inputs as well as the
outputs. Cargo.toml: `demangle = { path = "<repo>/.build/rust-baseline/9a63d8e/lib/demangle" }`.
Run as `cargo run -- <repo>/.build/rust-baseline/9a63d8e/lib/demangle/src/tests.rs`.

Generator, `src/main.rs`:

```rust
// Golden vectors for the Swift port of lib/demangle: what the baseline crate prints for
// truncations and mutations of its own test vectors, and for random bytes.
//
//   cargo run -- <baseline>/lib/demangle/src/tests.rs > demangle-golden.tsv
//
// The symbol lists are read out of the baseline's tests.rs (every string literal that starts
// with `_R` or `_ZN` inside the four tables), in the order its `all_vectors()` chains them:
// V0_COMPILER, V0_HAND, V0_SPEC, LEGACY. The xorshift generator and the mutation loops are
// copied from that file, so the Swift tests can replay the same inputs.
use demangle::demangle;

fn dm(sym: &[u8]) -> String {
    let mut s = String::new();
    demangle(sym, &mut s).unwrap();
    s
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn table(src: &str, name: &str) -> Vec<String> {
    let start = src.find(&format!("const {name}:")).expect("table");
    let end = start + src[start..].find("\n];").expect("end");
    let body = &src[start..end];
    let mut out = Vec::new();
    let mut chars = body.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '"' {
            continue;
        }
        let mut lit = String::new();
        while let Some(c) = chars.next() {
            match c {
                '\\' => {
                    lit.push(c);
                    lit.push(chars.next().unwrap());
                }
                '"' => break,
                _ => lit.push(c),
            }
        }
        if lit.starts_with("_R") || lit.starts_with("_ZN") {
            out.push(lit);
        }
    }
    out
}

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }
    fn below(&mut self, n: usize) -> usize {
        usize::try_from(self.next() % u64::try_from(n).unwrap()).unwrap()
    }
}

fn main() {
    let path = std::env::args().nth(1).expect("path to tests.rs");
    let src = std::fs::read_to_string(path).unwrap();
    let mut all: Vec<String> = Vec::new();
    for name in ["V0_COMPILER", "V0_HAND", "V0_SPEC", "LEGACY"] {
        all.extend(table(&src, name));
    }
    println!("# {} symbols", all.len());

    // Edge cases the tables above do not reach: constants, escapes, ABIs, `$u..$`, bad UTF-8.
    let extras: &[&[u8]] = &[
        b"_RINvCs1a_1c3fooKo1ffffffffffffffffffffffffffffffff_E",
        b"_RINvCs1a_1c3fooKoffffffffffffffffffffffffffffffff_E",
        b"_RINvCs1a_1c3fooKo000000000000000000000000000000000001_E",
        b"_RINvCs1a_1c3fooKo00000000000000000000000000000000000000_E",
        b"_RINvCs1a_1c3fooKh_E",
        b"_RINvCs1a_1c3fooKh0_E",
        b"_RINvCs1a_1c3fooKh9_E",
        b"_RINvCs1a_1c3fooKhff_E",
        b"_RINvCs1a_1c3fooKyffffffffffffffff_E",
        b"_RINvCs1a_1c3fooKnn1_E",
        b"_RINvCs1a_1c3fooKb_E",
        b"_RINvCs1a_1c3fooKb0_E",
        b"_RINvCs1a_1c3fooKb1_E",
        b"_RINvCs1a_1c3fooKb01_E",
        b"_RINvCs1a_1c3fooKb2_E",
        b"_RINvCs1a_1c3fooKc_E",
        b"_RINvCs1a_1c3fooKc27_E",
        b"_RINvCs1a_1c3fooKc22_E",
        b"_RINvCs1a_1c3fooKc5c_E",
        b"_RINvCs1a_1c3fooKc0a_E",
        b"_RINvCs1a_1c3fooKc7f_E",
        b"_RINvCs1a_1c3fooKc41_E",
        b"_RINvCs1a_1c3fooKc10ffff_E",
        b"_RINvCs1a_1c3fooKc110000_E",
        b"_RINvCs1a_1c3fooKcd800_E",
        b"_RINvCs1a_1c3fooKc000000041_E",
        b"_RINvCs1a_1c3fooKc100000041_E",
        b"_RINvCs1a_1c3fooKe_E",
        b"_RINvCs1a_1c3fooKe22_E",
        b"_RINvCs1a_1c3fooKe27_E",
        b"_RINvCs1a_1c3fooKe5c_E",
        b"_RINvCs1a_1c3fooKe0a09_E",
        b"_RINvCs1a_1c3fooKe00_E",
        b"_RINvCs1a_1c3fooKe1b_E",
        b"_RINvCs1a_1c3fooKe7f_E",
        b"_RINvCs1a_1c3fooKec280_E",
        b"_RINvCs1a_1c3fooKec2a0_E",
        b"_RINvCs1a_1c3fooKecc81_E",
        b"_RINvCs1a_1c3fooKee08080_E",
        b"_RINvCs1a_1c3fooKee280a8_E",
        b"_RINvCs1a_1c3fooKef09f9880_E",
        b"_RINvCs1a_1c3fooKef09f98_E",
        b"_RINvCs1a_1c3fooKeed_E",
        b"_RINvCs1a_1c3fooKe4_E",
        b"_RINvCs1a_1c3fooKRe68_E",
        b"_RINvCs1a_1c3fooKRe68c3a9_E",
        b"_RINvCs1a_1c3fooKQAj1_E",
        b"_RINvCs1a_1c3fooFK4a__bEuE",
        b"_RINvCs1a_1c3fooFK1_EuE",
        b"_RINvCs1a_1c3fooFK3a\xffbEuE",
        b"_RINvCs1a_1c3fooFK2u1EuE",
        b"_RNvCs1a_1cu3a_b",
        b"_RNvCs1a_1cu1_",
        b"_RNvCs1a_1cu2_a",
        b"_RNvCs1a_1cu5ab_99",
        b"_RNvCs1a_1cu8_wgv71a1",
        b"_RNvCs1a_1cu4abc_",
        b"_ZN8$u1f600$E",
        b"_ZN8$ud800$E",
        b"_ZN9$u110000$E",
        b"_ZN3$u$E",
        b"_ZN5$uAB$E",
        b"_ZN10$u1234567$E",
        b"_ZN6$u1b$aE",
        b"_ZN4$SP$E",
        b"_ZN5$XX$aE",
        b"_ZN4a..bE",
        b"_ZN3a..E",
        b"_ZN2_$E",
        b"_ZN4_$LT$GT$E",
        b"_ZN4h0123456789abcdefE",
        b"_ZN3foo17h0123456789ABCDEFE",
        b"_ZN3foo17h0123456789abcdegE",
        b"_ZN3foo3barE.llvm.123",
        b"_ZN3foo3barEx",
        b"_ZNE",
        b"_ZN99999999999999999999999999a",
        b"_ZN3foo\xff\xfe",
        b"_ZN3f\xc3\xb1E",
        b"_ZN2\xc3E",
        b"\xe2\x82",
        b"\xf0\x9f\x98",
        b"\xe0\x80\x80",
        b"\xed\xa0\x80",
        b"\xc0\xaf",
        b"\xf4\x90\x80\x80",
        b"\x80abc",
        b"ok\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80end",
        b"a\x1bb\xc2\x85c\xc2\xa0d",
        b"\xff",
        b"_R\xff",
        b"__R",
        b"__ZN",
        b"___ZN1aE",
    ];
    for s in extras {
        println!("X\t{}\t{}", hex(s), hex(&dm(s).into_bytes()));
    }
    // Every ASCII character as a string constant (`e`) and as a char constant (`c`).
    for v in 0u8..128 {
        let e = format!("_RINvCs1a_1c3fooKe{v:02x}_E");
        let c = format!("_RINvCs1a_1c3fooKc{v:x}_E");
        for s in [e, c] {
            println!("X\t{}\t{}", hex(s.as_bytes()), hex(&dm(s.as_bytes()).into_bytes()));
        }
    }

    // Truncations: every 7th end, and the last byte dropped.
    for (i, m) in all.iter().enumerate() {
        let m = m.as_bytes();
        for end in 0..m.len() {
            if end % 7 == 0 || end + 1 == m.len() {
                println!("C\t{i}\t{end}\t{}", hex(&dm(&m[..end]).into_bytes()));
            }
        }
    }

    // Random mutations, as `random_mutations_are_handled`; every 15th is printed.
    const ALPHABET: &[u8] = b"_0123456789BCDEFGIKLMNOPQRSTUVXYZabcehjlmnpsuvxyz$.";
    let mut rng = Rng(0x9E37_79B9_7F4A_7C15);
    let mut k = 0usize;
    for m in &all {
        for _ in 0..300 {
            let mut s = m.as_bytes().to_vec();
            for _ in 0..=rng.below(4) {
                let at = rng.below(s.len() + 1);
                let byte = if rng.below(8) == 0 {
                    u8::try_from(rng.below(256)).unwrap()
                } else {
                    ALPHABET[rng.below(ALPHABET.len())]
                };
                match rng.below(3) {
                    0 if at < s.len() => s[at] = byte,
                    1 if at < s.len() => {
                        s.remove(at);
                    }
                    _ => s.insert(at, byte),
                }
            }
            if k % 15 == 0 {
                println!("M\t{k}\t{}\t{}", hex(&s), hex(&dm(&s).into_bytes()));
            }
            k += 1;
        }
    }

    // Random bytes, as `random_bytes_are_handled`; every 100th is printed.
    let mut rng = Rng(42);
    for k in 0..20_000usize {
        let len = rng.below(48);
        let mut s: Vec<u8> = (0..len)
            .map(|_| u8::try_from(rng.below(128)).unwrap())
            .collect();
        let prefix: &[u8] = if rng.below(2) == 0 { b"_R" } else { b"_ZN" };
        s.splice(0..0, prefix.iter().copied());
        if k % 100 == 0 {
            println!("B\t{k}\t{}\t{}", hex(&s), hex(&dm(&s).into_bytes()));
        }
    }
}
```
