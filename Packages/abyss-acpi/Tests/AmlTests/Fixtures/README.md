# Golden vectors for lib/aml#1

`golden.tsv`: 203 lines of `kind<TAB>input<TAB>output`, made by running the generator below
against the baseline `aml` crate (9a63d8e, feature `asm`). The worker that ported the slice
ran it (`cargo run --offline`, output redirected to this file); the vectors are Rust's, not
hand-written. Re-run it to check: put the two files below in an empty crate (outside this
repository) and run `cargo run -q --offline > golden.tsv`; the output must be byte-identical.

Text inputs are the hex of their UTF-8 bytes (`-` for empty); byte inputs are hex. Outputs
that are text are hex of the text too, so no escaping is needed. Kinds:

- `seg_aml`: `NameSeg::from_aml` of four bytes: `ok:<seg>` or `none`.
- `seg_padded`: `NameSeg::from_str_padded`.
- `name_parse`: `NameString::parse`: `ok:<anchor>:<segment count>:<uses_search_rules>:<Display>` or `err:<Debug>`.
- `path_parse`: `AmlPath::parse`: `ok:<Display>:<last>` or `err:<Debug>`.
- `value`: `<key>:<width>` then `to_integer:to_buffer:to_aml_string` (`err` for a type mismatch).
  Keys are `i<8 bytes big-endian>`, `s<utf8 hex>`, `b<bytes>`, `p` (empty package), `u` (uninitialized).
- `pkg_len`, `int`, `name`, `method`, `scope`, `table`, `buffer`, `package`, `ifelse`, `powres`,
  `proc`, `checksum`: the assembler (`asm.rs`) output as hex.

`Cargo.toml`:

```toml
[package]
name = "aml-gen"
version = "0.0.0"
edition = "2021"

[dependencies]
aml = { path = "<repo>/.build/rust-baseline/9a63d8e/lib/aml", features = ["asm"] }

[workspace]
```

`src/main.rs`:

```rust
// Regenerates Tests/AmlTests/Fixtures/golden.tsv from the baseline aml crate (feature "asm").
// Each line is  kind \t input \t output ; text is hex of its UTF-8 bytes ("-" for empty).
use aml::asm;
use aml::name::Anchor;
use aml::{AmlPath, IntWidth, NameSeg, NameString, Value};

fn hex(b: &[u8]) -> String {
    if b.is_empty() {
        return "-".to_string();
    }
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn main() {
    // NameSeg::from_aml over four raw bytes.
    let segs: [[u8; 4]; 12] = [
        *b"_SB_", *b"PCI0", *b"\\___", *b"abcd", *b"1ABC", *b"A-BC", *b"____", *b"ZZZZ", *b"A\x80BC",
        *b"Z9_0", *b"@AAA", *b"[AAA",
    ];
    for s in segs {
        let r = NameSeg::from_aml(s).map_or("none".to_string(), |n| format!("ok:{n}"));
        println!("seg_aml\t{}\t{}", hex(&s), hex(r.as_bytes()));
    }
    // NameSeg::from_str_padded, NameString::parse, AmlPath::parse over text.
    let long_up = format!("{}X", "^".repeat(70000));
    let texts: Vec<String> = [
        "", "_SB", "_SB_", "PCI0", "A", "ABCDE", "abcd", "\\", "\\_SB.PCI0", "^^FOO", "^", "_STA", "FOO.", ".FOO",
        "A.B.C.D", "\\A.", "\\\\A", "^\\A", "A^B", "A1.2B", "A..B", "\\^A", "\u{e9}AB", "ABC\u{e9}",
    ]
    .iter()
    .map(|s| s.to_string())
    .chain(std::iter::once(long_up))
    .collect();
    for t in &texts {
        let h = hex(t.as_bytes());
        let r = NameSeg::from_str_padded(t).map_or("none".to_string(), |n| format!("ok:{n}"));
        println!("seg_padded\t{h}\t{}", hex(r.as_bytes()));
        let r = match NameString::parse(t) {
            Ok(n) => {
                let a = match n.anchor {
                    Anchor::Root => "root".to_string(),
                    Anchor::Relative(k) => format!("rel{k}"),
                };
                format!("ok:{a}:{}:{}:{}", n.segs.len(), n.uses_search_rules(), n)
            }
            Err(e) => format!("err:{e:?}"),
        };
        println!("name_parse\t{h}\t{}", hex(r.as_bytes()));
        let r = match AmlPath::parse(t) {
            Ok(p) => format!("ok:{}:{}", p, p.last().map_or("none".to_string(), |s| s.to_string())),
            Err(e) => format!("err:{e:?}"),
        };
        println!("path_parse\t{h}\t{}", hex(r.as_bytes()));
    }
    // Value conversions.
    let ints: [u64; 8] =
        [0, 1, 0xff, 0x1234_5678, 0x1_0000_0000, 0x1234_5678_9abc_def0, u64::MAX, 0xdead_beef];
    let strs = [
        "", "0x", "0X1f", "  12", "\t\n 0xAbC", "ffffffffffffffffff", "12g4", "g", "\u{a0}ff", "\u{3000}\u{2003}7",
        "0x0x1", "1_0", "FFFFFFFFFFFFFFFF1", " \u{85}\u{2028}a", "\u{1680}\u{202f}\u{205f}b", "\u{200b}1",
        "\u{2000}\u{200a}c", "0x\u{a0}1", "\u{e9}",
    ];
    let bufs: [&[u8]; 6] =
        [&[], &[1], &[1, 2, 3, 4, 5, 6, 7, 8, 9], &[0xff; 8], &[0xab, 0xcd, 0xef, 0x01, 0x02], &[0, 0, 0, 0, 1]];
    let mut vals: Vec<(String, Value)> = Vec::new();
    for i in ints {
        vals.push((format!("i{}", hex(&i.to_be_bytes())), Value::Integer(i)));
    }
    for s in strs {
        vals.push((format!("s{}", hex(s.as_bytes())), Value::String(s.to_string())));
    }
    for b in bufs {
        vals.push((format!("b{}", hex(b)), Value::Buffer(b.to_vec())));
    }
    vals.push(("p".into(), Value::Package(vec![])));
    vals.push(("u".into(), Value::Uninitialized));
    for (k, v) in &vals {
        for (wn, w) in [("w32", IntWidth::W32), ("w64", IntWidth::W64)] {
            let i = v.to_integer(w).map_or("err".to_string(), |x| format!("{x:016x}"));
            let b = v.to_buffer(w).map_or("err".to_string(), |x| hex(&x));
            let s = v.to_aml_string(w).map_or("err".to_string(), |x| hex(x.as_bytes()));
            println!("value\t{k}:{wn}\t{i}:{b}:{s}");
        }
    }
    // The assembler.
    for n in [
        0usize, 1, 61, 62, 63, 64, 100, 4093, 4094, 4095, 4096, 1_048_573, 1_048_574, 1_048_575, 1_048_576,
        200_000_000,
    ] {
        println!("pkg_len\t{n}\t{}", hex(&asm::pkg_len(n)));
    }
    for v in [0u64, 1, 2, 0xff, 0x100, 0xffff, 0x1_0000, 0xffff_ffff, 0x1_0000_0000, u64::MAX] {
        println!("int\t{v}\t{}", hex(&asm::int(v)));
    }
    for n in ["\\_SB.PCI0", "FOO", "^^BAR", "\\", "", "A.B.C", "\\_SB", "^", "^A.B", "\\A.B.C.D", "A_"] {
        println!("name\t{}\t{}", hex(n.as_bytes()), hex(&asm::name(n)));
    }
    let body = asm::cat(&[&asm::store(&asm::int(5), &[asm::LOCAL0]), &asm::ret(&[asm::LOCAL0])]);
    let m = asm::method("_STA", 0, &body);
    println!("method\t-\t{}", hex(&m));
    let dev = asm::device("DEV0", &asm::cat(&[&asm::name_op("_HID", &asm::string("PNP0A08")), &m]));
    let sc = asm::scope("\\_SB", &dev);
    println!("scope\t-\t{}", hex(&sc));
    let tbl = asm::table(b"DSDT", 2, &sc);
    println!("table\t-\t{}", hex(&tbl));
    println!("buffer\t-\t{}", hex(&asm::buffer(&[1, 2, 3])));
    println!(
        "package\t-\t{}",
        hex(&asm::package(&[asm::int(1), asm::string("x"), asm::buffer(&[9])]))
    );
    println!(
        "ifelse\t-\t{}",
        hex(&asm::cat(&[
            &asm::if_(&asm::int(1), &asm::ret(&asm::int(2))),
            &asm::else_(&asm::ret(&asm::int(3))),
            &asm::while_(&asm::int(0), &[0xa5]),
        ]))
    );
    println!("powres\t-\t{}", hex(&asm::power_resource("PWR0", 1, 0x0203, &asm::int(7))));
    println!("proc\t-\t{}", hex(&asm::processor("CPU0", 3, &asm::int(7))));
    let mut t = vec![0u8; 40];
    t[0] = b'S';
    t[4] = 40;
    asm::fix_checksum(&mut t);
    println!("checksum\t-\t{}", hex(&t));
}
```
