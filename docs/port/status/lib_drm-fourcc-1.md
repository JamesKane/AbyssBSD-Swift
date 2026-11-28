---
slice: lib/drm-fourcc#1
state: escalated
branch: worktree-wf_4801c6cd-f12-8
---

Escalated to a person by the reviewer. The translation itself is sound; one point needs a human decision.

Reason: the Rust file is MIT with `Copyright 2011 Intel Corporation` (derived from `drm_fourcc.h`). The Swift
port is headed BSD-2-Clause and drops both copyright lines. The worker followed PORTING_SPEC section 4.7
literally, so the slice cannot be right within the rules as written. Nothing in this repository says how
MIT-derived files should be headed; the Rust tree's policy check requires MIT plus a `// Copyright` line.
The local SPDX checks accept any identifier, so an MIT header would pass the tooling. The same question will
come up for 23 other MIT files in the baseline (`lib/amdgpu`, `lib/abi/src/drm.rs`, `drivers/panthor`,
`drivers/drmn`).

Minor fixable defects for the next cycle: zero-divisor trap at DrmFourcc.swift:355 (use `isMultiple(of:)`),
run-time-built table with nested `InlineArray` against section 4.3, missing golden vectors, and three unlisted
deviations (no public `FormatInfo` init, `lookup` returning a copy, `lookup` moved onto `FormatInfo`).
