---
slice: lib/demangle#1
state: ported
reviewer: port-reviewer
worker: port-worker
cycles: 3
tests: 19 of 19 Rust tests ported (18 carried over, writer_errors_propagate has no Swift form: see below)
---

Deviations from Rust (all listed in the headers of Sources/Demangle/*.swift):
- Width: Rust's `Demangled` ignores `{:>6}` and the like. The host-only Swift `Demangled` is a
  `Reportable`, so `out.write(Demangled(..), width: 6, align: .right)` pads (gives `[     x]`).
  Callers must not pass `width:` for a `Demangled`, as the Fmt doc comment warns. `write(demangled:)`
  has no width parameter.
- `demangle` writes to a `TextOutput`, which cannot fail, so it returns nothing; Rust's
  `Error::Fmt` is gone (the internal error type is `Failure { invalid, tooComplex }`).
- `&[u8]` is `Span<UInt8>`. `Demangled` (a `Display` adapter) is host-only and owns its bytes
  (a `Reportable` must be escapable, a `Span` is not); `TextOutput.write(demangled:)` is the
  Embedded form. Rust's `Demangled` derives Clone/Copy/Debug/PartialEq/Eq; the Swift one is
  Sendable/Hashable, no `DebugReportable` since nothing prints it with `{:?}`.
- `Sink` only counts, with a `live` flag; the real output is passed `inout` to each write
  (a struct cannot hold an `inout`, no `dyn`). `Sink::fmt(format_args!)` is split into
  `number` and the escape writers. The cap is checked on the same running totals.
- `char::escape_debug` has no Embedded form: EscapeTable.swift holds the 907 (first, last)
  ranges from U+0080 up, generated from Rust 1.99.0's std (generator in Fixtures/README.md);
  a test compares the table pair by pair and every sampled code point.
- u128 constants are converted to decimal on the hex text (no `__udivti3`).
- UTF-8 validation (`str::from_utf8`, `utf8_chunks`) is hand-written in Utf8.swift with
  Rust's rules.

Tests not carried over:
- `writer_errors_propagate`: a `TextOutput` write cannot fail, so there is no error path to test.
- `display_adapter_matches` is carried with `reportedText` for every golden vector. Its `{:>6}` check
  (`format!("[{:>6}]", Demangled(b"x")) == "[x]"`) is not carried: Rust's Display forwards to
  `demangle` and never pads, while the Swift `Demangled` goes through Fmt's
  `write(_:width:align:)`, which always pads, so the check has no Swift counterpart.

Added: `demangleMatchesRustGoldenVectors` and `escapeTableMatchesRustEscapeDebug`, replaying
the Rust generators (truncations, 1540 mutations, 200 random byte strings, 350 edge cases)
against vectors produced by the baseline crate (Tests/DemangleTests/Fixtures/README.md has the
generator source).

Notes for the reviewer: `Sink.count` uses `+=` where Rust used `saturating_add`: `length` is at
most `maxOutput` between calls and `n` is an in-memory length, so it cannot overflow.
The previous worker was OOM-killed; its uncommitted sources were reviewed against the Rust,
the tests were written afterwards, and the Embedded build passes on both arches.
