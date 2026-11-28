# Architecture decision records

An ADR records one decision, its context and its consequences. It is never edited after it is
accepted, except to add an amendment section at the end or to mark it superseded. A new decision
that replaces an old one is a new ADR.

| ADR | Title | Status |
|---|---|---|
| [0001](0001-record-architecture-decisions.md) | Record decisions; what carries over from AbyssBSD-Rust | Proposed |
| [0002](0002-toolchain.md) | Swift 6.4.0, Embedded, and the experimental features accepted | Proposed |
| [0003](0003-languages-and-the-mixed-boundary.md) | Swift first; C and assembly only where Swift cannot reach | Proposed |
| [0004](0004-tiers.md) | Tiers: kernel, loader, lib, user, host; and the checks that enforce them | Proposed |
| [0005](0005-distribution-scope.md) | This repository is the distribution; what v1 is | Proposed |
| [0006](0006-packaging-layout.md) | Packaging: Otorongo's layout, Otorongo as a sibling | Proposed |
| [0007](0007-port-baseline.md) | Port from AbyssBSD-Rust 9a63d8e, with a ledger, tests as the oracle | Proposed |
| [0008](0008-build-driver.md) | `abyss`, a Swift build driver, instead of CMake or cargo xtask | Proposed |
| [0009](0009-shared-slices-and-fallible-allocation.md) | Shared immutable slices (`Arc<[T]>`), and fallible allocation | Proposed |

The owner settled the substance of 0005–0008 on 2026-11-28 (Otorongo a sibling by path; v1 through
personality stage D2; the Rust tree frozen; a Swift build driver). They stay *Proposed* until the
owner accepts the wording.
