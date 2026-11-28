# ADR-0005: this repository is the distribution; what v1 is

- Status: Proposed (substance decided by the owner, 2026-11-28)
- Date: 2026-11-28

## Context

Three trees meet here:

- **AbyssBSD-Rust**: a FreeBSD-compatible kernel, loader and tools, at P10 (X870E bring-up). Its
  v1.0 is P11: self-hosting and hardening, judged by `VISION.md`'s Day 1 criteria. Its desktop
  plan was Scoria (R-ADR-0026), installed by `scoria-install`. Neither exists as code.
- **Otorongo**: a Mac OS X 10.2 Jaguar work-alike desktop in Swift, on FreeBSD and Wayland, at the
  end of its Phase 1. It is built to be the framework layer of the macOS personality
  (Otorongo `docs/PERSONALITY-BRIDGE.md`), and it says not to design against Scoria.
- **The macOS personality** (`Abi::Darwin64`, Rust `docs/macos-personality-design.md`): an
  exploratory design, stages D0–D6. None of it is code in the Rust tree.

The owner wants this repository to be the overall distribution, owning the graphical installer, and
to concentrate on the macOS personality for the desktop and the v1 the two culminate in.

## Decision

1. **This repository is the AbyssBSD distribution.** It owns the kernel and loader (ported from
   Rust), the macOS personality, the graphical installer, and the assembly of installable and
   live images. It consumes Otorongo (ADR-0006) and FreeBSD 15.x base and packages.
2. **Otorongo is the desktop.** It supersedes R-ADR-0018 and R-ADR-0026. Scoria is not built.
   The Rust tree's `INSTALLER.md` and `DESKTOP.md` keep their *patterns* (silent boot, one mode
   set, plan-then-act, privileged validator, greetd split, `bsdinstall`/`bectl` layouts). Their
   `scoria-*` components are renamed and re-homed:

   | Rust design | Here |
   |---|---|
   | `scoria-install` (unprivileged UI) | **Installer.app**, an Otorongo AppKit app |
   | `scoria-installd` (root, validates and runs the plan) | **`installd`**, user tier, with a host-tested `InstallPlan` lib |
   | `scoria-greetd` / `scoria-greet` | Otorongo's `loginwindow` (PAM), per its WINDOWSERVER-AND-SHELL §7 |
   | `cargo xtask live-image` | `abyss live-image` (ADR-0008) |

3. **v1 is all of:**
   - the Rust tree's Day 1 criteria (`VISION.md`): boots on QEMU, bhyve and both reference
     machines; FreeBSD 15.x `base.txz` multi-user from UFS2 on NVMe; `sshd`; `pkg install`;
     **self-hosting** (here: AbyssBSD builds itself with FreeBSD's `swift6` package); 90% of kyua
     for supported subsystems; no known memory-safety bugs; performance parity;
   - **Otorongo as the native session**, from the loader's splash to its `loginwindow`. That pulls
     in the Rust tree's M-G (KMS, at least `gop-kms` and one accelerated GPU path) and the M-D
     kernel items Otorongo's WindowServer needs (DRM/KMS, evdev, `sound(4)`, seatd, devd);
   - the **graphical installer**, from a live medium;
   - the **macOS personality through stage D2**, including the kernel seams its design borrows
     from the deferred Linux and Windows designs (a `Process` personality, mapping-origin
     dispatch, VFS `altroot`, case-insensitive `namei`, `imgact_binmisc`: Track M0 in the
     roadmap), none of which exists at the baseline; then `Abi::Darwin64`, `lib/macho`, `sys/mach` and
     `mach_msg2`, the commpage, `ulock`, `darwinrun`, `dyld`, `libobjc`, `libdispatch` over
     `workqueue`/`kevent_qos`, the Swift runtime, and `darwinlaunchd`. Exit: unmodified macOS
     command-line tools (Swift, Objective-C, C++, Rust) run under `/compat/darwin` on both ISAs.
4. **After v1 (v1.x):** personality D3 (Tier-1 AppKit for games, Vulkan passthrough), D4–D5 (Metal),
   D6 (general GUI apps on Otorongo's kits rebuilt as Mach-O, Otorongo's option A). Also RV64 (the
   Rust P12), the Linux and Windows personalities, and OpenZFS (M-Z).
5. **The personality's AbyssBSD-authored runtime is Swift**, not Rust. This amends the personality
   design's G6 and §8, and answers Otorongo `PERSONALITY-BRIDGE.md` §7 Q3. Its open questions
   Q1 (APSL), Q3 (macOS identity) and Q5 (ground truth from a Mac) are settled at stage D0, by
   ADR, before D1 code.

## Consequences

- The v1 critical path is the kernel port (S0–S8 in `docs/ROADMAP.md`), then graphics and the
  personality in parallel. The installer's UI waits for Otorongo's AppKit (its Phase 2+), but its
  privileged half and plan model can be built and tested as soon as the kernel runs `base.txz`.
- Install layouts are ZFS in the Rust design, and M-Z is post-v1. v1's installer therefore writes
  UFS2 (SU+J) with FreeBSD's own `bsdinstall` layout, and gains ZFS boot environments with M-Z.
  `docs/ROADMAP.md` records this as an open question for the owner.
