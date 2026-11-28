# Golden vectors for Fmt

`int-formats.tsv` is Rust's own `format!` output (rustc 1.99, 2026-11-28): one line per
`type, value (decimal), spec, output`, tab-separated, for every integer specifier the
AbyssBSD-Rust baseline uses, over `u8`…`u128`, `usize`, `i8`…`i128` and `isize` at their edge values
(0, 1, -1, -42, 9, 10, 15, 16, MIN, MAX/2, MAX). 3,078 lines.

It was made by a throwaway Cargo program (not committed: no Rust in this tree), whose
`main.rs` is:

```rust
macro_rules! specs {
    ($t:ident, $v:expr) => {{
        let v: $t = $v;
        specs!(@ $t, v, "", "02", "03", "05", "09", ">9", "9", "<6", "x", "X", "02x", "04x", "08x", "02X",
               "#x", "#X", "#04x", "#06x", "#07x", "#010x", "#018x", "b", "#b", "08b", "#010b", "o", "#o");
    }};
    (@ $t:ident, $v:ident, $($s:literal),*) => {{
        $( println!("{}\t{}\t{}\t{}", stringify!($t), $v, $s, format!(concat!("{:", $s, "}"), $v)); )*
    }};
}
macro_rules! unsigned { ($($t:ident),*) => {{ $( for v in [0 as $t, 1, 9, 10, 15, 16, 42, $t::MAX / 2, $t::MAX] { specs!($t, v); } )* }}; }
macro_rules! signed { ($($t:ident),*) => {{ $( for v in [0 as $t, 1, -1, -42, 9, 10, 15, 16, $t::MIN, $t::MAX] { specs!($t, v); } )* }}; }
fn main() {
    unsigned!(u8, u16, u32, u64, u128, usize);
    signed!(i8, i16, i32, i64, i128, isize);
}
```

Run it with `cargo run --release > int-formats.tsv` in an empty crate with no dependencies.
