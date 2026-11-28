# ADR-0006: packaging follows Otorongo; Otorongo is a sibling

- Status: Proposed (substance decided by the owner, 2026-11-28)
- Date: 2026-11-28

## Context

Otorongo's ADR-0007 splits it into several SwiftPM packages under `Packages/`, with path
dependencies, no root `Package.swift`, and a `tools/dev` script that builds them in dependency
order. Each package becomes a FreeBSD port, with `otorongo` as a meta-port. AbyssBSD-Rust was one
Cargo workspace of 146 crates. The idioms guide (§8.2) warns that fine-grained crates are costly in
Embedded Swift: every cross-module generic must be `@inlinable`, globals are copied into clients,
and compilation is whole-module.

## Decision

- **The same shape as Otorongo.** `Packages/abyss-<name>/`, each with its own `Package.swift`
  (tools-version 6.2, SPDX header), path dependencies between them, no root manifest, and
  `tools/dev build|test|check|ci` in dependency order. A package name is `abyss-<name>`. A module
  name is UpperCamelCase.
- **Otorongo stays its own repository** at `../Otorongo`, consumed by `path:` dependencies (for
  example `../../../Otorongo/Packages/otorongo-appkit`) until a kit's API settles. Then it moves
  to `url:` + version, with no source change, as Otorongo's ADR-0007 already plans. Nothing in
  this tree copies Otorongo code. Otorongo must keep running on stock FreeBSD, so nothing it
  depends on lives here.
- **Crates merge into modules along real boundaries**: what the loader shares, what the host
  tests, and the kernel. `docs/PORTING.md` gives every crate a target package and module. The
  planned packages:

  | Package | Tier | Holds |
  |---|---|---|
  | `abyss-devtools` | host | `abyss` (the build driver), the generators (`TableGen`, syscallgen, rgegen) |
  | `abyss-support` | lib | small shared pieces: `Crc`, `Addr`, guid, intmap, radix, logring, idregs, demangle, crypto |
  | `abyss-formats` | lib | byte formats: elf, gpt, fat, ufs, cd9660, ustar, geom, devtree, smbios, scsi, usb, xhci, hid, hda, font, vtterm |
  | `abyss-acpi` | lib | acpi-tables, aml, acpi-platform, the AML corpus |
  | `abyss-gpu` | lib | amdgpu, nvgpu, panthor command and layout libraries, edid, drm-fourcc, kms-check |
  | `abyss-abi` | lib + C headers | FreeBSD 15.x ABI layouts and the generated syscall table; later the Darwin ABI |
  | `abyss-boot` | lib, loader | `BootProto`, the EFI bindings, `loader-efi` |
  | `abyss-kernel` | kernel (+ lib) | `Arch` (C/asm boundary), `Mmio`, the kernel proper, net, fs, drivers; host-testable cores as lib modules |
  | `abyss-darwin` | lib, kernel, user | `MachO`, `DarwinAbi`, `Mach`, `darwinrun`, `dyld`, `libobjc`, `libSystem`, `darwinlaunchd` |
  | `abyss-installer` | lib, user | `InstallPlan`, `installd`, Installer.app (on Otorongo AppKit) |
  | `abyss-dist` | host | image recipes, the ports overlay, the `abyssbsd` meta-port |

  Packages are created when their first module is ported, not before.
- **Embedded modules are SwiftPM targets too.** SwiftPM builds them hosted, for tests. The driver
  (ADR-0008) compiles the same sources as Embedded for each arch. A module's source directory is
  `Packages/<pkg>/Sources/<Module>/`.
- **What ships, and how:**
  - the kernel and loader are files in the image (`/boot/kernel/kernel`, the ESP's
    `BOOTX64.EFI`/`BOOTAA64.EFI`), installed by the installer and by `abyss`. They are not packages;
  - user-tier programs (`installd`, `darwinrun`, the Darwin runtime bundle, Installer.app) are
    FreeBSD ports in `abyss-dist`'s overlay, one port per package, the same scheme as Otorongo;
  - the **`abyssbsd` meta-port** depends on `otorongo` and the AbyssBSD ports. The live medium is
    FreeBSD `base.txz` plus the AbyssBSD kernel and loader plus `pkg install abyssbsd`;
  - `.app` and `.framework` bundles follow Otorongo's ADR-0006 and ARCHITECTURE §5 paths, so
    Launch Services indexes the installer and the personality's bundles like any other.

## Consequences

- Cross-package internals are `@_spi(Abyss)`, so the boundary shows, as in Otorongo.
- Nothing is registered by hand. Each ported package's `Package.swift`, the Embedded module
  list and the package order are generated from `docs/port/plan.json` and the module
  directories present (`abyss packages`, `abyss order`), so parallel slices never conflict on
  them (PORTING_SPEC §3). `abyss-devtools` is the one hand-written manifest.
- Splitting the kernel into a few modules is a performance question: `@inlinable` everywhere,
  global copies. It is decided with measurements when the kernel is ported (S3), not now.
