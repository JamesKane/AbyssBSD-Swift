# Architecture

- Status: Draft, 2026-11-28. The decisions are in [adr/](adr/README.md); this page puts them
  together.

## 1. The distribution

```
 ┌──────────────────────────────── AbyssBSD v1 ─────────────────────────────────┐
 │ Otorongo session (../Otorongo): loginwindow · WindowServer · Finder · Dock … │
 │ Installer.app (Otorongo AppKit) ─► installd (root)            [abyss-installer]│
 │ /compat/darwin: darwinrun · dyld · libobjc · libSystem · …      [abyss-darwin] │
 │ FreeBSD 15.x base.txz and packages (unmodified)                                │
 ├────────────────────────────────────────────────────────────────────────────────┤
 │ kernel (Embedded Swift + C/asm boundary): FreeBSD 15.x ABI, Abi::Darwin64       │
 │   [abyss-kernel] [abyss-abi] [abyss-formats] [abyss-acpi] [abyss-gpu] [support] │
 ├────────────────────────────────────────────────────────────────────────────────┤
 │ loader-efi (Embedded Swift, no heap)                               [abyss-boot] │
 └───────────────────────── UEFI + ACPI, amd64 and arm64 ───────────────────────┘
```

The kernel runs unmodified FreeBSD 15.x userland (R-ADR-0004), so Otorongo, which is ordinary
FreeBSD userland, runs on it with no personality. The macOS personality is a separate
`Abi::Darwin64` for Mach-O programs ([ADR-0005](adr/0005-distribution-scope.md)).

## 2. Tiers

| Tier | Rules | Code |
|---|---|---|
| kernel | Embedded, no ARC, no heap collections, no existentials | `abyss-kernel`, the `Mach` module |
| loader | kernel's rules, and no heap at all | `loader-efi` |
| lib | Embedded-clean and host-tested; the strictest consumer's rules | `abyss-support`, `-formats`, `-acpi`, `-gpu`, `-abi`, `BootProto`, `MachO`, `InstallPlan` |
| user | full Swift on FreeBSD | `installd`, Installer.app, the Darwin runtime |
| host | full Swift, Foundation | `abyss-devtools`, tests |

[ADR-0004](adr/0004-tiers.md) lists the forbidden features and the checks.

## 3. Languages

Swift, plus C23 and assembly only where Swift 6.4 cannot reach. Each such file says why in its
header ([ADR-0003](adr/0003-languages-and-the-mixed-boundary.md)). C headers own the layouts that
assembly, firmware or FreeBSD userland read. The build adds only POSIX shell (`tools/dev`).

## 4. Packages and build

Otorongo's layout ([ADR-0006](adr/0006-packaging-layout.md)): `Packages/abyss-<name>/`, each with
its own `Package.swift` and path dependencies, and no root manifest. The order in `tools/dev` is:

| Package | Tier | Depends on |
|---|---|---|
| `abyss-devtools` | host | — |
| `abyss-support` | lib | — |

More are added as the port reaches them (the planned list is in ADR-0006).

- **Host:** SwiftPM builds and tests each package (`tools/dev test`).
- **Embedded:** the driver `abyss` ([ADR-0008](adr/0008-build-driver.md)) compiles the same
  module sources, whole-module, for `x86_64-unknown-none-elf` and `aarch64-none-none-elf`, into
  `.build/embedded/<arch>/`. It checks undefined symbols against the runtime contract, and checks
  linked images for ARC.
- **Images:** `abyss image` (from S2) links the loader and kernel with linker scripts.
  `abyss live-image` (Track I) assembles the medium.

## 5. Where things are

| Path | What |
|---|---|
| `Packages/` | the packages |
| `tools/dev` | the developer driver |
| `docs/adr/` | decisions |
| `docs/ROADMAP.md` | phases and tracks to v1 |
| `docs/PORTING.md` | the ledger: every Rust crate, its target, its status |
| `.swift-version` | the pinned toolchain |

## 6. Reference trees (read-only from here)

| Tree | For |
|---|---|
| `~/Projects/OS/AbyssBSD-Rust` at `9a63d8e` | the code being ported, its design docs, its tests |
| `~/Projects/OS/rust-to-swift-idioms` | how each Rust idiom becomes Swift, and the 6.4.0 probes |
| `~/Projects/desktop/Otorongo` | the desktop, consumed by path |
| `~/Projects/OS/VectraOS` | a working Embedded Swift kernel: build flags, checks, the C/asm boundary |
| `~/Projects/OS/freebsd-src` | FreeBSD's behaviour (reference, never transliterated) |
