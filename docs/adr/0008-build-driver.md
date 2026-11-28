# ADR-0008: `abyss`, a Swift build driver, instead of CMake or cargo xtask

- Status: Proposed (substance decided by the owner, 2026-11-28)
- Date: 2026-11-28

## Context

AbyssBSD-Rust's entry point for everything is `cargo xtask` (16k lines): tests, QEMU boots, images,
remote runs on the build server, benchmarks, `abi-check`, policy. Embedded Swift images need what
SwiftPM cannot express: whole-module builds per arch, `.S` and C sources, linker scripts, the
UEFI PE conversion, and checks on linked objects. VectraOS uses CMake and Ninja for its images,
with SwiftPM for the host. CMake would add a language to the stack this rewrite is meant to
shrink.

## Decision

- **`abyss`**, an executable in `Packages/abyss-devtools`, is the build driver. It calls the
  pinned toolchain's `swiftc`, `clang`, `ld.lld` and `llvm-*` directly. It succeeds `cargo xtask`
  subcommand by subcommand.
- **SwiftPM** builds and tests every package on the host. `tools/dev` (shell, Otorongo's shape)
  runs SwiftPM in dependency order and builds and calls `abyss`.
- Subcommands now: `tablegen [--check]`, `embedded [module…]` (with the per-module ARC check),
  `check-arc <image>`, `selftest`. Planned, roughly in the order the phases need them: `image` (loader and kernel per arch),
  `run`/`test --tier boot|stress` (QEMU), `lint`, `unsafe-report`, `syscallgen`, `abi-check`,
  `--remote` (the build server), `perf`, `live-image`, `ports`.
- **Every check has a control.** A check that looks at linked objects is proved by `abyss selftest`
  on a positive and a negative control, built for every arch. The first one written
  (`check-arc`) passed its positive control vacuously at first, because the optimiser promoted
  the object to the stack. That is why the controls exist.
- `tools/dev ci` is what a change must pass: `check`, every package's tests, `abyss embedded`,
  and `abyss selftest`. It grows with each phase.

## Consequences

- The stack for building AbyssBSD is Swift plus POSIX shell, and the toolchain's clang and lld.
- Builds are not incremental at the image level at first. Embedded builds are whole-module
  anyway, and the driver can add timestamps when compile times call for it.
