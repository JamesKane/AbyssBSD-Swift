# Fmt: text output without `core::fmt`

- Status: **Accepted** by the owner, 2026-11-28 (§4: hand-written reports, typed formats, 256-byte
  messages). Slice `new/fmt#1` (PORTING_SPEC §6).
- Module: `Fmt` in `abyss-support`, tier lib. Every Embedded slice that prints waits for it.

## 1. What it replaces

Rust's `core::fmt` gives the kernel `format_args!`, `write!`, `kprintln!`, `Display` and `Debug`
without a heap. Embedded Swift has no formatting engine, and `String` interpolation is ARC
(forbidden in kernel, loader and lib code; ADR-0004). How the baseline uses formatting
(greps over `lib sys drivers kernel boot arch`, 2026-11-28):

| Use | Count | Notes |
|---|---:|---|
| `{}` / `{name}` (Display) | 4,336 | the bulk: messages |
| `{:?}` (Debug) | 518 | mostly derived `Debug` on enums and small structs, in messages |
| `{:#x}` | 364 | `0x` + lowercase hex, no padding |
| `{:02x}` / `{:04x}` / `{:08x}` / `{:x}` / `{:02X}` | 79 / 25 / 24 / 35 / 13 | zero-padded hex |
| `{:#010x}` / `{:#018x}` / `{:#06x}` / `{:#04x}` / … | 74 / 14 / 5 / 7 / … | `0x` + zero padding; the width **includes** the `0x` |
| `{:02}` / `{:03}` / `{:09}` | 18 / 10 / 5 | zero-padded decimal |
| `{:>9}` / `{:8}` / `{:6}` | 4 / 4 / 3 | space padding (numbers align right by default) |
| `{:x?}` / `{:#x?}` | 17 | Debug with hex integers |
| `kprintln!` | 278 | the kernel console |
| `impl Display` / `impl Debug` | 25 / 23 | hand-written |
| `impl fmt::Write for …` (sinks) | 14 | console, fixed buffers, `String` |

Some of this text is **ABI-visible**: sysctl strings, `dmesg` lines that FreeBSD tools parse,
`/dev` names, error strings returned to userland. Those must be byte-for-byte what the Rust
code produced. Log messages need only be readable.

## 2. Design (as proposed; §6 is the API as built, and wins where they differ)

### 2.1 Sinks: `TextOutput`

```swift
public protocol TextOutput {
    mutating func write(utf8: Span<UInt8>)
}
extension TextOutput {
    public mutating func write(_ s: StaticString)
    public mutating func write(_ v: some BinaryInteger, _ f: IntFormat = .decimal)
    public mutating func write(_ m: borrowing Message)          // §2.3
    public mutating func write(_ r: borrowing some Reportable)  // §2.4
}
```

`mutating`, unlike VectraOS's nonmutating `TextOutput`, because a buffer sink advances. Sinks
the module provides:
- `BufferOutput`: writes into a caller's `MutableSpan<UInt8>`, counts, and records truncation.
  It replaces `impl fmt::Write` for fixed buffers, and is what sysctl and devfs names use, with
  no length limit beyond the buffer;
- `CountingOutput`: measures without writing (two-pass sizing, as Rust code does with `fmt::Write`
  counters).

The console, the log ring and similar sinks belong to their own modules, which conform to the
protocol.

### 2.2 Integer formats: `IntFormat`

One value type covers every specifier the baseline uses, with the same output as Rust:

| Rust | `IntFormat` |
|---|---|
| `{}` | `.decimal` |
| `{:02}` | `.decimal(pad: 2)` (zeros) |
| `{:>9}` / `{:9}` (numbers) | `.decimal(width: 9)` (spaces, right-aligned) |
| `{:x}` / `{:X}` | `.hex` / `.upperHex` |
| `{:08x}` / `{:02X}` | `.hex(pad: 8)` / `.upperHex(pad: 2)` |
| `{:#x}` | `.prefixedHex` |
| `{:#010x}` | `.prefixedHex(pad: 10)` (the width counts the `0x`, as in Rust) |
| `{:#b}` / `{:o}` (rare) | `.binary(…)`, `.octal(…)` |

Signed values print a `-` as Rust does. `{:x}` of a negative number prints two's complement in
Rust, and `IntFormat` does the same.

### 2.3 Messages: interpolation with no allocation

```swift
kprintln("cpu \(cpu) up, stack at \(top, .prefixedHex(pad: 18))")
throw .invalid("bad entry \(index) in \(table)")    // where an error carries text
```

`Message` is `ExpressibleByStringInterpolation` with `StaticString` literals. Its interpolation
writes into an inline buffer, so building one allocates nothing.

**Probed 2026-11-28 on 6.4.0** (scratch `fmt.swift`, both arches, `-Osize`, the driver's
flags). `"cpu \(cpu) up at \(addr, hex: true, width: 16)\n"` compiles with no refcounting and no
allocator live after `--gc-sections`, the call path is about 350 bytes, and a hosted run prints
`cpu 3 up at 0xffff800000201000` exactly.

- `appendInterpolation` overloads: integers (with an optional `IntFormat`), `StaticString`,
  `Span<UInt8>` (UTF-8 bytes, such as a name read from disk), `Bool`, and `some Reportable`.
- **Capacity** is fixed per message (§4 Q2). On overflow the message ends in `…` and records
  that it was truncated: a log line is cut short, never lost. ABI-visible text never goes
  through `Message`: it writes straight to its destination through `TextOutput`, so it is
  never truncated.
- Porting is close to mechanical: `kprintln!("x {} y {:#x}", a, b)` becomes
  `kprintln("x \(a) y \(b, .prefixedHex)")`.

### 2.4 Display and Debug: `Reportable`

```swift
public protocol Reportable {
    func report(to out: inout some TextOutput)    // Display: {} and {:?}
}
```

- `impl Display` → `report(to:)`.
- `impl Debug` (hand-written) → `report(to:)`, or `debugReport(to:)` where a type has both and
  they differ.
- **Derived `Debug`** has no Swift equivalent without reflection (§4 Q1).
- In host code, a `Reportable` type also gets `description` through one generic extension under
  `#if !hasFeature(Embedded)`, so tests compare strings. That replaces Addr's hand-written text
  forms.

## 3. Tests (the `new` slice's contract, since there is no Rust test floor)

- **Golden vectors from Rust itself.** A scratch Cargo program prints `format!` output for
  every `IntFormat` case against a fixed set of values (0, 1, 9, 10, 15, 16, `u64::MAX`,
  `i64::MIN`, widths shorter and longer than the digits). It goes in
  `Tests/FmtTests/Fixtures/int-formats.txt`, and the Swift tests must match it byte for byte.
- Truncation and `…` behaviour, `BufferOutput` at exact capacity, an empty interpolation.
- `tools/dev embedded Fmt` on both arches, with no ARC.

## 4. Decisions (made 2026-11-28; the chosen option is marked)

1. **Derived `Debug` (518 `{:?}` sites).** Choose one:
   - **(a) Hand-written. CHOSEN.** The worker writes `report(to:)` for each type that is
     actually printed; an enum's report is a `switch` over its case names. It is mechanical, the
     output is only logs, and it adds nothing to the build.
   - **(b) A `@Reportable` macro** that derives it (swift-syntax, compile-time only, like
     Otorongo's `@Responder` and VectraOS's IPC macro). That means less code, but swift-syntax
     becomes a pinned SwiftPM dependency, and every worker's fresh worktree rebuilds it (minutes
     each, unless the build cache is shared).
   - (a) can become (b) later without changing call sites: a macro would generate the same
     `report(to:)`.
2. **`Message` capacity. CHOSEN: 256 bytes** on the stack, enough for any
   console line in the baseline (the longest `kprintln!` format string is well under 200 bytes
   before arguments). A larger `LongMessage` (1 KiB) covers the few panic dumps that need it.
3. **Spelling of formats. CHOSEN: typed values** (`.prefixedHex(pad: 10)`: checked by the
   compiler, and free at run time) or Rust's own spec strings (`\(x, "#010x")`, parsed at run
   time: a more mechanical port, but a typo is a runtime bug).

## 5. Built (2026-11-28)

- `TextOutput`, `IntFormat`, `TextBuffer` (`Message` is 256 bytes, `LongMessage` 1,024),
  `Reportable` and `CountingOutput` are in `Packages/abyss-support/Sources/Fmt`, and `UniqueArray<UInt8>`
  conforms as an unlimited sink.
- All **3,078 golden vectors** from Rust's `format!` match byte for byte
  (`Tests/FmtTests/Fixtures`, with the generator's source in its README).
- An Embedded client (`EmbeddedClients/Fmt`) uses it as the kernel will: a console sink,
  interpolated messages with formats, a `Reportable` enum, and truncation. It passes the
  driver's `expect: no-alloc` check on both arches, so the message path reaches neither ARC nor
  the allocator. The check was proved by a control client that allocates and fails it.

## 6. API as built (authoritative for porters)

The independent review (cycle 1, 2026-11-28) changed the following from §2:

| Need | Use |
|---|---|
| a sink | `protocol TextOutput: ~Copyable { mutating func write(utf8: Span<UInt8>) }`. Take one as `inout some TextOutput & ~Copyable` |
| text, bytes, integers, `bool` | `out.write("…")`, `out.write(utf8: span)`, `out.write(n, .prefixedHex(pad: 10))`, `out.write(flag)` |
| a `char` | `out.write(scalar: c)`, `\(scalar: c)` (labelled, so `write(":")` stays a `StaticString`) |
| `{}` of a value | conform to `Reportable` (`report(to:)`): `out.write(v)`, `\(v)` |
| `{:?}` when it differs from `{}` | also conform to `DebugReportable` (`debugReport(to:)`): `out.write(debug: v)`, `\(debug: v)` |
| `{:<15}`, `{:>8}`, `{:15}` on text (on a `Reportable`, only where the Rust `impl Display` honours the width with `f.pad`: one using `write!` ignores it) | `out.write("name", width: 15)` (text defaults to `.left`, as Rust's), `\(utf8: name, width: 15)`, `\(v, width: 24, align: .right)` for a `Reportable`. Widths count Unicode scalars, as Rust's count chars |
| integer specifiers | `IntFormat` presets (§2.2, plus `.hex(width:align:)`, `.octal(pad:)`, `.prefixedUpperHex(pad:)`, `.prefixedOctal(pad:)`). `radix` is an enum (`.binary`, `.octal`, `.decimal`, `.hex`). Zero fill ignores alignment, as Rust's `0` flag does |
| a log or console line | `let m: Message = "… \(x) …"` (256 bytes; `LongMessage` 1,024), then `console.write(m)`. Truncation keeps whole UTF-8 sequences and ends in `…`. `withBytes` shows the kept part, without the mark |
| **ABI-visible text into caller memory** (sysctl, names) | `withBufferOutput(over: &mutableSpan) { out in … }` returns `(result, count, truncated)`. It never adds a mark. Text that doesn't fit is dropped from the first byte that doesn't, so a truncated result can end mid-scalar, as a byte-copying `fmt::Write` would. The caller fails, as the Rust code did, when `truncated` is set |
| ABI-visible text of unbounded size | `UniqueArray<UInt8>` is a sink (it allocates, growing geometrically) |
| measuring | `CountingOutput` (`count` bytes, `scalars`) |
| host tests | `x.reportedText`, `x.debugReportedText`, `message.string` (under `#if !hasFeature(Embedded)`) |

`BufferOutput` holds a raw pointer behind an `@unsafe init`, rather than a `~Escapable`
`MutableSpan`. A `~Escapable` sink was probed and works, but it would force every `report(to:)`
in the tree to be spelled `inout some TextOutput & ~Copyable & ~Escapable`. The scoped
`withBufferOutput` keeps callers free of `unsafe`.
