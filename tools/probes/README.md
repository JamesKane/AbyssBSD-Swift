# Compiler probes

Small programs that pin down a compiler behaviour the port depends on. Re-run them on every
toolchain upgrade (ADR-0002) with `tools/probes/run.sh`, and update the table. When a bug is
fixed, relax the rule it backs in docs/PORTING_SPEC.md.

## `swap-uniquearray-local.swift`: generic swap of a `UniqueArray` element with a local

Found 2026-11-28 by Collections' drop-count tests (docs/design/COLLECTIONS.md §6), and reduced
here. `T` is a `~Copyable` struct whose `deinit` decrements a live count; each case should
leave the count at 0.

| Case | Shape | 6.4.0 `-Onone` | 6.4.0 `-O` |
|---|---|---|---|
| A | **generic**: `var e: E? = nil; swap(&array[i], &e); other.append(e)` | **double drop, then a crash** (live −4) | **the compiler crashes** (signal 6) |
| B | the same, concrete (non-generic) | correct | correct |
| C | generic: `other.append(array[i].take())` | correct | correct |
| D | **generic**: `var e: E? = nil; swap(&array[i], &e)`, then `e` dropped | **leak** (live 4) | correct |
| E | generic: `swap(&array[i], &consumingParameter)`, non-optional | correct | correct |
| F | generic: `swap(&a[i], &b[i])` between two arrays | correct | correct |
| G | generic: `swap(&inoutOptional, &local)` without `UniqueArray` | correct | correct |

**The rule it backs** (PORTING_SPEC §4.4): in generic `~Copyable` code, don't swap a
`UniqueArray` element with a local. Use `array[i].take()` and assignment. Swapping two slots
(`swapAt`, case F) is fine. Not yet reported upstream: the owner decides whether to file it.
The Embedded `-Osize` build of the earlier Deque, which used shape A, compiled without the
compiler crash, so whether Embedded code is miscompiled the same way is unknown. The rule
applies everywhere.
