---
slice: lib/aml#1
state: escalated
branch: worktree-wf_4801c6cd-f12-5
---

Escalated to a person: still has defects after 3 review cycles.

1. [blocking] Packages/abyss-acpi/Sources/Aml/Value.swift:205: `Value.buffer` (line 205) and `Value.package`
   (line 207) hold `UniqueArray`, but the Rust crate `try_reserve`s the very `Vec`s that become these
   payloads. interp/exec.rs:1306-1310 does `b.try_reserve_exact(n).map_err(|_| Error::NoMemory)?` and then
   returns `Value::Buffer(b)`. interp/exec.rs:1334-1352 does `elems.try_reserve(..)` and
   `elems.try_reserve(1)` and then builds `Value::Package(elems)`. ADR-0009 section 2 and ALLOC.md section 3
   say a `Vec` that is ever `try_reserve`d is a `TryArray` for its whole life, not only at the fallible
   site. As declared, lib/aml#3 can only keep `NoMemory` on firmware-controlled sizes by reshaping this
   public type, or else it turns the error into a trap. Wanted: `TryArray<UInt8>` and `TryArray<Value>`
   payloads, with `clone()` (line 222), `toBuffer`, `bufferBytes`/`packageElements` and the tests adjusted.
   `Value.string` is not affected. Unsure whether this belongs to this slice: the `try_reserve` sites are
   in #3's files, section 5.1 limits the worker to its own files, and ADR-0009's Consequences names only the
   two `Namespace.add` sites for #1. Either make the change, or leave an owner note saying #3 is to reshape
   `Value`.
2. [blocking] Packages/abyss-acpi/Sources/Aml/Name.swift:147: `NameString.segs` is `UniqueArray<NameSeg>`
   (line 147; built at line 181), but Rust's stream.rs:176-182 (lib/aml#2) does
   `segs.try_reserve_exact(count).map_err(|_| Error::NoMemory)?` and then returns
   `NameString { anchor, segs }`. Same whole-life `TryArray` rule, same doubt about which slice owns it.
   The header line 27 ("Every `Vec::push` is an infallible append: allocation failure traps") is true of
   name.rs alone but wrong for the field across the crate. Wanted: `segs: TryArray<NameSeg>`; `parse` keeps
   Rust's infallible pushes by trapping on a failed reserve. `clone()`, `==` and `AmlPath.parse`'s hand-off
   of `n.segs` need adjusting. `AmlPath.segments` is never fallibly grown in Rust and may stay `UniqueArray`.
3. [minor] Packages/abyss-acpi/Sources/Aml/Aml.swift:51: The deviation note at lines 50-52 says "The other
   `Vec`s are `UniqueArray`s, whose growth traps". That is false for the crate: `NameString.segs`,
   `Value::Buffer` and `Value::Package` are `try_reserve`d in stream.rs and interp/exec.rs with
   `Error::NoMemory`. Left as written, it tells the #2 and #3 workers that trapping is the ported behaviour.
   Correct the note together with the two type changes.

All paths above are in the worker worktree .claude/worktrees/wf_4801c6cd-f12-5.
