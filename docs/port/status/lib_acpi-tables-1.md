---
slice: lib/acpi-tables#1
state: ported
reviewer: port-reviewer
worker: port-worker
cycles: 2
tests: 0 of 0 Rust tests ported (the slice has none; 18 new Swift tests cover its code)
---

Deviations from Rust: all listed in the header comments of Lib.swift (module-wide) and of each file.
In short:
- Borrowed views (`&'a [u8]`) are `Span<UInt8>`, so `Sdt`, `Tables`, `Csrt`, `Fadt`, `Gtdt`, `GtBlock`,
  the iterators and `PhysMem` itself are `~Escapable`, with `@_lifetime(copy ...)` annotations. `PhysMem`'s
  `bytes(at:length:)` copies the memory value's lifetime, which is Rust's `'a`.
- Iterators whose items are `Result` are structs with `mutating func next() throws(AcpiError) -> T?`
  (an error is one throw; where Rust ends the walk after an error, so does `next()`; `Tables.iter()` keeps
  going after a bad table, as Rust does). They are not `Sequence`s (Swift cannot yield `~Escapable` items).
- `Error` is `AcpiError`; `[u8; 4]` signatures are `Signature`; `Malformed(&'static str)` carries a
  `Malformed` (id plus message), equal by id, because `StaticString` is not `Equatable` and reading it
  needs `unsafe` (ceiling 0). Ids are assigned in AcpiError.swift; next free: 8.
- `parse` functions are failing initialisers (`Hpet(parsing:)`, `Fadt(parsing:)`, ...); `dbg2::serial_ports`
  is `serialPorts(_:)`; `Gas::parse` is `Gas(parsing:at:)`; `hpet::BlockId` is `HpetBlockId`.
- Accessors without arguments are computed properties; `FadtFlags(pub u32)` etc. take `rawValue`.
- `console_uart` is NOT ported here: it calls `spcr::parse`, which is in slice #2 (the plan lists
  `deps: []` for #1, but lib.rs's `console_uart` cannot compile without it). Slice #2 should add it as an
  extension of `Tables` using `SerialPort`/`UartKind` from Lib.swift, plus `Malformed` ids from 8.
- `Sdt.read` and `Tables.init` treat a `PhysMem` that returns fewer bytes than asked as `.unreachable`
  where Rust would panic on the index (trust boundary of the trait, defensive only).
- Derived `Debug` is a hand-written `Reportable` on the printed types only, matching Rust's derived output:
  `AcpiError` (`Unreachable(4096)`, `BadChecksum([72, 80, 69, 84])`, `Malformed("GAS out of bounds")`),
  `Signature`, `Malformed`, `UartKind`, `AddressSpace` (kernel/src/acpi.rs:39,84,94; loader-efi devices.rs:49,51).
  Audit of the other consumers (kernel, sys/acpi, drivers/smmu) found no `{:?}` of any other type of this slice.
  Derived `PartialEq` is `Equatable` on every type that has it, content-comparing where a slice is held
  (`Sdt`, `Csrt`, `Fadt`, `Gtdt`, `ResourceGroup`, `Resource`, `GtBlock`, `PlatformTimer`).
- `Malformed.init` is internal (only this module mints reasons, so id equality is message equality); the
  reason constants are public. Slice #2 adds ids from 8.
- All-`pub`-field structs have public memberwise initialisers: `Gas`, `PmTimer`, `DmaController`,
  `TimerInterrupt`, `GtFrame`, `Watchdog`, `Hpet`, `Resource`.
- `~Escapable` and statics (reviewer item 3). Probed on 6.4.0 (`swiftc -enable-experimental-feature Lifetimes
  -typecheck`): a `~Escapable` struct whose init is `@_lifetime(immortal)` can be a global `let`/`var`, also
  as `Optional`; a `PhysMem` conformer with an immortal init (the kernel's DMAP) gives `Tables(mem:rsdp:)` an
  immortal lifetime by `@_lifetime(copy mem)`, and `nonisolated(unsafe) var tables: Tables<DmapMem>?`
  compiles and `tables?.find(..)` works. Consequence: the kernel cannot use a generic `Once<T>` (needs
  `T: Escapable`); it keeps its own optional global. A struct holding one must itself be `~Escapable`.
  Probe source: p4.swift (PM protocol, T<M>, Dmap with immortal init, `nonisolated(unsafe) var tables: T<Dmap>?`).
- `Sdt.read` accepts a span that is at least 36 bytes even if shorter than the length field, as Rust does with
  whatever `mem.bytes` returns (the comment now says so); `SpanMemory.bytes` uses `addingReportingOverflow`
  (Rust `checked_add`), tested with an address near `Int.max`.
- New: `SpanMemory`, a `PhysMem` over a `Span<UInt8>` at a base address. The generated test target has no
  `Lifetimes` feature, so a test cannot declare its own `~Escapable` memory; slice #3's testutil can use it.
- Rust's `Option<&[u8]>` `.get(a..b)` is the internal `Span.get(_:_:)`; `unwrap_or(&[])` is `tail(from:)`.
  `Span` has no `??`, so those are written out.

Arithmetic: every `+` was checked. Offsets from u32 fields are `Int` (64-bit), so `GROUP_HEADER + shared`,
`off + len` and `count * 40` cannot overflow, except where Rust used `checked_add`/`checked_mul`, which are kept
(`addingReportingOverflow`, `multipliedReportingOverflow`). `wrapping_add` in the checksum is `&+`;
`saturating_mul(8)` is `UInt8(clamping:)`; the one narrowing `as` (`BlockId` fields) is `truncatingIfNeeded`.

Tests not carried over: none (the slice has no `#[test]`; `testutil.rs` and `tests/*.rs` belong to slices #3
and #4). The 18 tests in AcpiTablesTests.swift are new and exercise the slice (sdt/tables, GAS, HPET, FADT,
CSRT, DBG2, GTDT, the shared `Entries` walk through GTDT). The Swift Testing macros reject `~Escapable`
operands, so the tests copy results into locals and use `thrown`/`expectNone` helpers.

Notes for the reviewer: the `~Escapable` design is the main judgement call; the Embedded build for both
arches passes with no ARC and `-Werror StrictMemorySafety`. `Gtdt.virtualEl2`'s overlap test and
`platformTimers()`'s four-way match were transcribed arm by arm. In `serialPorts`, Rust's
`State::Failed(Some(e))` loop is the `.failed(AcpiError?)` state, which throws once and then yields `nil`.
