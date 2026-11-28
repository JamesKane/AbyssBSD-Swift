# ADR-0001: record decisions; what carries over from AbyssBSD-Rust

- Status: Proposed
- Date: 2026-11-28

## Context

AbyssBSD (this tree) rewrites AbyssBSD-Rust (`~/Projects/OS/AbyssBSD-Rust`) in Swift 6.4, and grows
it into a distribution with the Otorongo desktop, a macOS personality and a graphical installer.
AbyssBSD-Rust has 27 ADRs. Most of them are about the *system* (what it runs, on what hardware, how
fast), not about Rust, and they still hold.

## Decision

Decisions are recorded as ADRs in `docs/adr/`, numbered from 0001 in this tree. AbyssBSD-Rust's
ADRs are cited as **R-ADR-nnnn**.

**Carried over.** These bind this tree as if they had been written here. They were chosen by
title and summary when this ADR was written, not re-read in full. Each one is **reviewed when the
first subsystem it governs is ported**, and amended here if it assumes something Rust-specific
(R-ADR-0012, 0020, 0021 and 0024 are the likeliest: they name crates, traits and Rust types):

| R-ADR | Decision |
|---|---|
| 0004 | ABI target: FreeBSD 15.x userland until 16.0-RELEASE |
| 0005 | Monolithic static kernel: no loadable modules |
| 0006 | UEFI and ACPI only; our own loader and ACPI |
| 0007 | BSD-2-Clause, clean implementation; never consult GPL code |
| 0008, 0009, 0017 | Reference hardware: Orange Pi 6 Plus, Ryzen X870E, BPI-SM10 |
| 0010 | QEMU first |
| 0011, 0014 | Performance parity: each measured component within 2% of FreeBSD 15.1 (geometric mean) |
| 0012, 0020, 0021, 0027 | Driver model, platform crates (here: modules), driver selection, `_OSI` and device properties |
| 0013, 0015, 0016, 0019 | VFS, USB/input/vt, multi-user, networking |
| 0022, 0023, 0024, 0025 | SMMUv3 in P9, hardware scope, zones as exact layout classes, graphics ABI |

**Superseded here:**

| R-ADR | By | Why |
|---|---|---|
| 0002 dependency policy (no crates, `core` + `alloc`) | [0003](0003-languages-and-the-mixed-boundary.md), [0004](0004-tiers.md) | The language changed. The principle (nothing third-party on the device) stays. |
| 0003 stable Rust, built-in targets | [0002](0002-toolchain.md) | The language changed. |
| 0018, 0026 desktop (ADE, then Scoria) | [0005](0005-distribution-scope.md) | Otorongo is the desktop. |

R-ADR-0001 (recording decisions) is restated by this ADR.

## Consequences

- An ADR here that contradicts a carried-over R-ADR must say so and supersede it explicitly.
- The Rust tree's design documents (`docs/*.md` there) remain the behavioural reference for each
  subsystem as it is ported. Where one names a Rust mechanism, the port follows the
  rust-to-swift-idioms guide (`~/Projects/OS/rust-to-swift-idioms/guide/`).
