// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust boot/bootproto/src/layout.rs (9a63d8e).
//
// The kernel virtual address layout, identical on every architecture.
//
// Only the top 128 TiB is used, which is the whole upper half on x86_64
// (4-level paging) and the upper half of TTBR1's 256 TiB on aarch64 with a
// 48-bit VA.
//
//     0xffff_8000_0000_0000  DMAP: all RAM at phys + DMAP_BASE (64 TiB)
//     0xffff_c000_0000_0000  kernel virtual memory: stacks, kmem (4 TiB)
//     0xffff_f000_0000_0000  device window: loader-made MMIO mappings (64 GiB)
//     0xffff_ffff_8000_0000  kernel image link address, + KASLR slide
//
// Differences from Rust:
// - Constants are camelCase (`DMAP_BASE` is `dmapBase`, ...).
// - The `const _: () = { assert!(...) }` block has no Swift form (no const evaluation),
//   so the same assertions run as the `layoutInvariants` test instead.
// - `dmap` and `dmapToPhys` are ordinary functions, not `const fn`.

import Addr

/// Base of the physical direct map.
public let dmapBase: UInt64 = 0xffff_8000_0000_0000
/// Size of the DMAP window. RAM above this is not mapped.
public let dmapSize: UInt64 = 1 << 46

/// Base of the kernel virtual memory arena (kernel stacks, `kmem`).
public let kvaBase: UInt64 = 0xffff_c000_0000_0000
/// Size of the kernel virtual memory arena.
public let kvaSize: UInt64 = 1 << 42

/// Base of the window the loader puts early device mappings in.
public let deviceWindowBase: UInt64 = 0xffff_f000_0000_0000
/// Size of the device window.
public let deviceWindowSize: UInt64 = 1 << 36

/// The address the kernel ELF is linked at.
public let kernelLinkBase: UInt64 = 0xffff_ffff_8000_0000
/// KASLR slides are multiples of this, which is also the physical
/// alignment of the image.
public let kaslrAlign: UInt64 = 2 << 20
/// Number of possible slides: `slide = n * kaslrAlign, n < kaslrSlots`.
public let kaslrSlots: UInt64 = 256
/// Largest kernel image the layout leaves room for.
public let kernelMaxSize: UInt64 = 1 << 30

/// The DMAP address of `p`, or `nil` if `p` is beyond the DMAP.
@inlinable
public func dmap(_ p: PhysAddr) -> VirtAddr? {
    if p.value < dmapSize {
        // Cannot overflow: p < 2^46 and dmapBase + 2^46 <= kvaBase.
        return VirtAddr(dmapBase + p.value)
    }
    return nil
}

/// The physical address behind DMAP address `v`, or `nil` if `v` is not in
/// the DMAP.
@inlinable
public func dmapToPhys(_ v: VirtAddr) -> PhysAddr? {
    guard v.value >= dmapBase else { return nil }
    let off = v.value - dmapBase
    return off < dmapSize ? PhysAddr(off) : nil
}
