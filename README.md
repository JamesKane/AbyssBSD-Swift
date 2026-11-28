# AbyssBSD

**A FreeBSD-compatible operating system in Swift, with a Mac OS X-style desktop and a macOS
personality.** AbyssBSD is the distribution: a kernel and UEFI loader that run unmodified FreeBSD
15.x userland on amd64 and arm64, the [Otorongo](../Otorongo) desktop as its session, a graphical
installer, and an `Abi::Darwin64` personality for unmodified macOS command-line programs.

It is a rewrite of [AbyssBSD-Rust](../../OS/AbyssBSD-Rust) in Swift 6.4, to bring the stack down to
one language of our own (Swift), plus the C and assembly that Swift cannot replace.

**Status (2026-11-28):** S0 (foundation) is done. The toolchain is pinned, the decisions are
recorded, the build driver and its checks exist, and two Rust libraries (`crc`, `addr`) are ported
as exemplars. They pass their host tests and build as Embedded Swift for both architectures. See
[docs/ROADMAP.md](docs/ROADMAP.md) for the road to v1 and [docs/PORTING.md](docs/PORTING.md) for
the ledger of the 146 Rust crates.

## Working in the tree

```sh
tools/dev test               # every package's host tests, in dependency order
tools/dev embedded           # [lib] modules as Embedded Swift, amd64 and arm64
tools/dev check              # SPDX headers; generated tables up to date
tools/dev ci                 # everything a change must pass
tools/dev abyss tablegen     # regenerate the generated tables
tools/dev abyss selftest     # prove the image checks catch what they claim to
```

The toolchain is Swift 6.4.0 (`.swift-version`), found through swiftly, or set `ABYSS_TOOLCHAIN`
to a toolchain root.

| Path | What |
|---|---|
| `Packages/abyss-support` | small shared libraries (`Crc`, `Addr`, …), tier [lib] |
| `Packages/abyss-devtools` | `abyss`, the build driver; the generators |
| `docs/` | [ARCHITECTURE](docs/ARCHITECTURE.md), [ROADMAP](docs/ROADMAP.md), [PORTING](docs/PORTING.md) (ledger), [PORTING_SPEC](docs/PORTING_SPEC.md) (the rules), [port/SLICES](docs/port/SLICES.md), [adr/](docs/adr/README.md) |
| `.claude/workflows/port-slices.js` | the port workflow; its agents are `.claude/agents/port-*.md` |

## Licence

BSD-2-Clause ([LICENSE](LICENSE)); dependencies are listed in [LICENSES.md](LICENSES.md).
