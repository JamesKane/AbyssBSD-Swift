# Roadmap

- Status: Draft, 2026-11-28. S0 is done.
- Scope: [ADR-0005](adr/0005-distribution-scope.md).
- Porting rules: [ADR-0007](adr/0007-port-baseline.md).

Phases have hard exit criteria, as in AbyssBSD-Rust's roadmap. A phase is done when its exit passes
on **both** amd64 and arm64, not when the code is written. The port phases S1–S8 re-walk the Rust
phases P0–P11, because each Rust exit is what proved that code. Each S phase ends where its Rust
phase ended, with the same tests, the same QEMU boots and the same parity suites.

**Port first, new work after** (owner's instruction, 2026-11-28). Genuinely new work waits
until the port is done, unless it would be harder to retrofit later than to do now
([PORTING_SPEC.md §6](PORTING_SPEC.md)). So:
- `Fmt` and `Collections` come before S1's fan-out;
- the personality's kernel seams (Track M0) go into the port slices that own those types;
- Track G is mostly port work (the Rust tree's `sys/drm` and GPU drivers), so it runs with the
  S phases, and only its Otorongo acceptance is new;
- Tracks D, I and M (D0–D2) start after S8.

```
S0 Foundation ─► Fmt, Collections ─► S1 Libraries ─► S2 Loader ─► S3 Kernel entry ─► S4 Core kernel
                                                                                          │
     ┌────────────────────────────────────────────────────────────────────────────────────┘
     ▼
S5 Devices, ACPI, storage ─► S6 Userspace + VFS ─► S7 Multi-user + networking ─► S8 Hardware, hardening, self-hosting
     (M0 seams land inside S4–S7's slices)    G Graphics (port work, alongside S5–S8)    │
                                                                                          ▼
                                          D Otorongo session ─► I Installer ─► M macOS personality D0 → D1 → D2
                                                                                          │
                                                                                          ▼
                                                                 v1 = S8 + G + D + I + M(D2)
```

The port itself runs as the `port-slices` workflow (`.claude/workflows/port-slices.js`, rules
in [PORTING_SPEC.md](PORTING_SPEC.md)). Within each S phase it ports the ready slices, and a
person sets each blocking convention (the C boundary, the C-header layouts, the kernel split)
by hand before its slices unblock.

## S0: Foundation — done 2026-11-28

- The pinned toolchain, ADR-0001 to ADR-0008, the porting ledger, `tools/dev`, and the `abyss`
  driver with `tablegen`, `embedded`, `check-arc` and `selftest`.
- Exemplars that fix the conventions: `Crc` (a `const fn` table → a generated literal table) and
  `Addr` (newtypes → `Address<Space>`; host-only text forms; the runtime-symbol contract).
- **Exit (met):** `tools/dev ci` passes. Host tests are green on 6.4.0, both modules build as
  Embedded for amd64 and arm64, and `check-arc` rejects its positive control and accepts its
  negative one on both arches.

## S1: Libraries (Rust P0, lib/*) (L)

- Every `lib/*` crate, and `kernel/table`, into `abyss-support`, `abyss-formats`, `abyss-acpi`,
  `abyss-gpu` and `abyss-abi`, with their ~940 `#[test]`s. The other ~1,070 host tests belong to
  `lib + kernel` crates and come with them in S4–S8, as host-tested lib cores.
- `syscallgen` and `rgegen` as Swift generators. `abyss-abi`'s layouts as C headers with
  `static_assert` (ADR-0003), and `abyss abi-check` against FreeBSD's headers on the build server.
- A `Fmt` module (`TextOutput`, `report(_:to:)`) to replace `Display`, and a `Mmio` module over
  `_Volatile` (ADR-0002).
- **Exit:** every lib row in the ledger is *ported*, `tools/dev ci` passes, and `abi-check` passes.

## S2: Loader (Rust P1, loader half) (M)

- `BootProto` (the `BootInfo` hand-off as a C header), the EFI bindings, and `loader-efi`, with a
  C entry shim for the `ms_abi` entry (`boot/entry.c` shape) and PE conversion in `abyss image`.
- No-allocation link check on `loader.efi`, `--orphan-handling=error`.
- **Exit:** the loader boots under OVMF and AAVMF, reads the kernel, builds the initial page
  tables, exits boot services, and jumps, on both arches. `abyss test --tier boot` exists.

## S3: Kernel entry (Rust P1, kernel half) (M)

- `Arch`: the `asm!` sites as `static inline` C headers, the `global_asm!` blocks as `.S`, the
  linker script, and the kernel entry as `@c @implementation`.
- Decide the kernel module split, with build times and `@inlinable` costs measured (ADR-0006).
- **Exit:** the Rust P1 exit (a serial banner on both arches, EL1 and EL2 on arm64, warm reset),
  and `check-arc` passes on the kernel image.

## S4: Core kernel (Rust P2) (L)

- Physical and virtual memory, the slab, `Sync` (locks guarding no value; closure-scoped
  `withLock`), the scheduler, IRQs, timers, epoch, and the in-kernel test registry.
- **Exit:** the Rust P2 exit, including `test --tier stress` and the `p2` parity suite.

## S5: Devices, ACPI, storage, and the USB/input track (Rust P3) (L/XL)

- **Exit:** the Rust P3 exit, and the USB track's milestones as far as the Rust tree reached.

## S6: First userspace and VFS (Rust P4, P5) (L)

- **Exit:** `/rescue/sh`, then the Rust P5 exit (UFS2, tmpfs, msdosfs, cd9660; `p5` parity).

## S7: Multi-user and networking (Rust P6, P7) (XL)

- **Exit:** FreeBSD 15.x `base.txz` multi-user in QEMU and bhyve, `sshd` reachable, kyua as far as
  the Rust tree's numbers, and the `p6` and `p7` parity suites.

## S8: Hardware, hardening, self-hosting (Rust P8–P11) (XL)

- Orange Pi 6 Plus, then X870E (the Rust P10 work left undone at the baseline), then the Rust
  P11 list (SU+J, swap, IOMMU on x86, idle and frequency, hardening, performance pass).
- **Self-hosting:** `pkg install swift6` on AbyssBSD, build AbyssBSD with it, and boot the result.
- **Exit:** the Rust `VISION.md` Day 1 criteria.

## Track G: Graphics (Rust M-G) (L)

- `gop-kms`, then virtio-gpu (2D, then Venus), then the native GPUs (RDNA2, `panthor`).
- **Exit:** the Rust M-G acceptance (stock Sway from FreeBSD packages, a `foot` window and
  glmark2), *and* Otorongo's WindowServer showing its desktop on the same paths.

## Track D: The Otorongo session (Rust M-D's kernel items) (M)

- The kernel items Otorongo's WindowServer and `loginwindow` need: DRM/KMS with syncobj
  timelines, evdev, `sound(4)`, devd events, seatd, PAM, and the silent boot from the loader's
  splash to `loginwindow` with one mode set (Rust `INSTALLER.md` §3.5).
- Otorongo's side (its own roadmap): the WindowServer is its Phase 2, the shell (Finder, Dock) its
  Phase 4, and the PAM greeter in `loginwindow` its Phase 6. Until Phase 6, Track D boots to an
  autologin session.
- **Exit:** power on, then the Otorongo login window on both reference machines; log in; the Finder
  and the Dock run.

## Track I: Installer (M)

- `InstallPlan` (lib: the plan, its validation, the command list it would run; host-tested),
  `installd` (user, root: validates the plan again and carries it out), and Installer.app (an
  Otorongo AppKit app). The Rust `INSTALLER.md` principles B1–B6 apply. The live medium is built
  by `abyss live-image`.
- The track starts after S8 (new work comes after the port). Installer.app also waits until
  Otorongo's AppKit can draw a window (Otorongo Phase 3).
- **Exit:** from the live medium, install to the second NVMe of each reference machine. The
  installed system boots to `loginwindow`, and FreeBSD's tools (`gpart`, `fsck_ffs`, `bectl`
  once ZFS arrives) understand what the installer wrote.

## Track M: macOS personality, D0–D2 (L/XL)

- **D0:** surveys and policy, settled by ADR: APSL-2.0 (Q1), runtime MSL prevalence (Q2, for
  later), the macOS identity presented (Q3), and the ground-truth Mac in the CI loop (Q5).
- **M0, the kernel seams:** the personality design (§9.2) borrows these from the Linux and Windows
  designs, but those personalities are v1.x, and **none of the seams exists** at the baseline
  (no `Process` ABI field; the only `enum Abi` is umtx's 32-bit compat selector). They are v1
  work, built here for Darwin first and shaped so Linux64 and Nt64 can reuse them:
  - a personality field on `Process` (`Abi::FreeBsd64` / `Abi::Darwin64`), with zero cost on
    FreeBSD's hot paths (R-ADR-0011);
  - mapping-origin syscall dispatch (`Native` or `Darwin` per `sys/vm` mapping) on amd64, and the
    `svc #0x80` / `x16` split in the arm64 vector;
  - VFS `altroot` (`/compat/darwin`) and case-insensitive `namei` lookups;
  - `imgact_binmisc`, so the kernel hands Mach-O to `darwinrun` without parsing it;
  - `shared_page` extended to a commpage, `TPIDRRO_EL0` and `GSBASE` for Darwin TLS, and 16 KiB
    page rounding on arm64 (personality design §4.2).
  M0 is not a separate step: each seam goes into the port slice that owns its type (the plan puts
  a `seam:` note on those slices), because retrofitting the hottest kernel paths later costs more.
  D0–D2 start after S8.
- **D1:** `Abi::Darwin64`, `DarwinAbi`, `MachO`, `Mach` (ports, rights, port sets, `mach_msg2`),
  the commpage, `ulock`, `darwinrun`, and a minimal `libSystem`.
- **D2:** `dyld` (chained fixups, `@rpath`), `libdispatch` over `workqueue`/`kevent_qos`,
  `libobjc` (the 64-bit non-fragile ABI), the Swift runtime, and `darwinlaunchd` (bridged to
  Otorongo's `bootstrapd`, per its PERSONALITY-BRIDGE §7 Q4 default).
- **Exit:** the personality design's D2 exit. Unmodified macOS CLI tools (Swift, ObjC, Rust, C++,
  Homebrew binaries) run under `/compat/darwin` on both ISAs.

## Open questions for the owner

1. **v1's install layout.** The Rust design installs onto ZFS with boot environments, but OpenZFS
   (M-Z) is after Day 1. The proposal is UFS2 SU+J with `bsdinstall`'s layout for v1, and ZFS in
   v1.x. Alternatively, M-Z moves into v1.
2. **The graphics bar for v1.** Is one accelerated path per reference machine (RDNA2 on the X870E,
   `panthor` on the Orange Pi) required, or is `gop-kms` with software rendering enough for v1?
3. **Sway as acceptance.** Should stock Sway stay a Track G acceptance test of the DRM ABI next to
   Otorongo? The proposal is yes: it tests the ABI independently of our own compositor.
4. **FreeBSD's `swift6`** must ship the Embedded stdlib for both triples for S8's self-hosting.
   If it doesn't, AbyssBSD needs its own toolchain port.
