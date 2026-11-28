---
slice: lib/aml#1
state: escalated
branch: worktree-wf_4801c6cd-f12-5
---

Escalated to a person by the reviewer (head 947a98d9e86f). Two blocking defects cannot be fixed by the worker inside the rules, and each needs a person's decision.

1. `Arc<[u8]>` has no sanctioned form for a lib module. The spec and ADR-0004 reserve the Arc decision to the kernel-split exemplar, and the plan did not gate lib/aml on it. The worker substituted a namespace-owned blob store (`Packages/abyss-acpi/Sources/Aml/Namespace.swift`, lines 16-21, 50-53, 236-273). It never frees blobs, whereas Rust frees a Connection descriptor with its field nodes, so repeated method calls leak. It also ties method bytes to a borrow of the whole namespace, which the interpreter slices (lib/aml#3, #4) cannot hold while mutating it. All blobs share one contiguous array, so each table load may reallocate and copy earlier tables.

2. `try_reserve` -> `Error::NoMemory` became a trap in `Namespace.add` (Namespace.swift lines 380 and 383). The fallible reserve that `docs/design/COLLECTIONS.md` 2.4 names (`reserve(_:) throws(AllocError)`) does not exist in the tree, so there is nothing to port it to.

Minor items for whenever the slice is reopened:
- `RegionSpace` lacks a `Reportable` although `sys/acpi` formats it (deps.rs:116); add `report(to:)` with `Oem(n)`/`Reserved(n)`, and list the dropped `Debug` as a deviation.
- `withChildren` allocates a copy per call where Rust borrows; try a direct span borrow, else use `childCount`/`child(_:at:)` or document the allocation.
- `Boxed<T>` stands in for `UniqueBox` on an unverified 6.4.0 finding (a `~Copyable` enum recursive through `UniqueBox` blows up MandatoryPerformanceOptimizations in Embedded mode); the probe under `tools/probes` is still owed by a person.

Checked and fine: parity of name parsing, segment ordering, value conversions, namespace operations and generation wrap, host types and defaults, and the assembler; 0 Rust tests and 29 Swift tests passing; `golden.tsv` reproduced byte for byte (203 lines); `tools/dev embedded Aml` builds on amd64 and arm64; no `unsafe`, no tier violations, nothing outside the module changed.
