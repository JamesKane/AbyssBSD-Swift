// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/guid/src/v1.rs (9a63d8e).
//
// Version-1 (time and node) UUIDs, as `uuidgen(2)` makes them.
//
// The generator keeps the last UUID it gave out: a new batch whose clock
// has not moved past the last one's takes the next clock sequence, and
// a batch for a new node a random one. The node is the first Ethernet
// address the system registered, or a random multicast address until
// there is one. A batch of `count` UUIDs takes `count` consecutive
// clock values. The time and clock-sequence fields are in the host's
// byte order (`struct uuid`'s fields), the clock sequence big-endian.
//
// Behavior reference: sys/kern/kern_uuid.c (`kern_uuidgen`,
// `uuid_node`, `uuid_time`, `uuid_ether_add`, `uuid_ether_del`).
//
// Differences from Rust:
// - Rust's module `v1` is the namespace `V1`; `clock(unix_secs, nanos)` is
//   `V1.clock(unixSecs:nanos:)`, `ether_add`/`ether_del` are `etherAdd`/`etherDel`.
// - `random: &mut impl FnMut() -> u32` is a non-escaping `() -> UInt32`, and the
//   output slice is `inout MutableSpan<InlineArray<16, UInt8>>`.
// - A 6-byte address is held inside as a 48-bit big-endian `UInt64` (equality is the
//   same); the API takes `InlineArray<6, UInt8>`.
// - The derived `Debug` of `Generator` (and of the private `Node` and `Last`) is not
//   carried over: the baseline has no consumer (kernel/src/uuid.rs holds and calls a
//   Generator, nothing formats one). `EtherError`'s is a hand-written `DebugReportable`.
// - `Generator` is `Sendable` (Rust's is auto `Send + Sync`), so a kernel global can hold it.
// - `Generator` is `~Copyable`: Rust's has no `Clone`/`Copy`, and a copy would repeat UUIDs.
// - Host byte order is little-endian on both targets; a big-endian build swaps.

import Fmt

/// Version-1 UUIDs.
public enum V1 {
    /// 100-nanosecond intervals from the Gregorian reform (1582-10-15) to the
    /// Unix epoch.
    static let gregorianOffset: UInt64 = 0x01B2_1DD2_1381_4000
    /// The clock is 60 bits.
    static let timeMask: UInt64 = (1 << 60) - 1
    /// How many Ethernet addresses are kept (`UUID_NETHER`).
    static let nether = 4

    /// The clock for a UUID: 100-nanosecond intervals since the Gregorian
    /// reform, 60 bits, from the time since the Unix epoch.
    public static func clock(unixSecs: UInt64, nanos: UInt32) -> UInt64 {
        (gregorianOffset &+ (unixSecs &* 10_000_000) &+ (UInt64(nanos) / 100)) & timeMask
    }

    /// An Ethernet address slot (`struct uuid_macaddr`).
    enum Node: Equatable {
        case empty
        /// Made up for want of an interface: multicast, so no interface's.
        case random(UInt64)
        /// A registered interface's.
        case unique(UInt64)
    }

    /// The last UUID given out (`uuid_last`).
    struct Last {
        var time: UInt64
        /// Without the variant bits.
        var seq: UInt16
        var node: UInt64
    }

    /// Why an Ethernet address was not taken or removed.
    public enum EtherError: Error, Sendable, Equatable {
        /// Multicast, locally administered, or all zeros (`EINVAL`).
        case invalid
        /// Already registered (`EEXIST`).
        case exists
        /// No room (`ENOSPC`).
        case full
        /// Not registered (`ENOENT`).
        case absent
    }

    /// The generator's state.
    public struct Generator: ~Copyable, Sendable {
        var last: Last?
        var ether: InlineArray<4, Node>

        public init() {
            last = nil
            ether = InlineArray(repeating: .empty)
        }

        /// The node: the first slot's address, a random multicast one made
        /// now if there is none (`uuid_node`).
        private mutating func node(_ random: () -> UInt32) -> UInt64 {
            if ether[0] == .empty {
                var n: UInt64 = 0
                // Three random 16-bit words: the low two bytes of each, low byte first.
                for _ in 0..<3 {
                    let r = random()
                    n = n << 8 | UInt64(r & 0xff)
                    n = n << 8 | UInt64((r >> 8) & 0xff)
                }
                n |= 1 << 40
                ether[0] = .random(n)
            }
            switch ether[0] {
            case .random(let n), .unique(let n): return n
            case .empty: return 0
            }
        }

        /// Fills `out` with consecutive UUIDs from clock value `now`
        /// (``V1/clock(unixSecs:nanos:)``), `random` supplying the clock sequence when it starts
        /// over and the node while it is made up (`kern_uuidgen`).
        public mutating func generate(
            now: UInt64, random: () -> UInt32, into out: inout MutableSpan<InlineArray<16, UInt8>>
        ) {
            let node = self.node(random)
            let time = now & V1.timeMask
            let seq: UInt16
            if let l = last, l.node == node, l.time != 0 {
                if l.time >= time {
                    seq = (l.seq &+ 1) & 0x3fff
                } else {
                    seq = l.seq
                }
            } else {
                // Masked to 14 bits.
                seq = UInt16(truncatingIfNeeded: random() & 0x3fff)
            }
            let count = UInt64(out.count)
            last = Last(time: (time &+ count &- 1) & V1.timeMask, seq: seq, node: node)
            let seqField = seq | 0x8000
            var t = time
            for k in 0..<out.count {
                let low = UInt32(truncatingIfNeeded: t)
                let mid = UInt16(truncatingIfNeeded: t >> 32)
                let hi = (UInt16(truncatingIfNeeded: t >> 48) & 0xfff) | 1 << 12
                var u = InlineArray<16, UInt8>(repeating: 0)
                V1.putNative(&u, 0, UInt64(low), 4)
                V1.putNative(&u, 4, UInt64(mid), 2)
                V1.putNative(&u, 6, UInt64(hi), 2)
                u[8] = UInt8(truncatingIfNeeded: seqField >> 8)
                u[9] = UInt8(truncatingIfNeeded: seqField)
                for j in 0..<6 {
                    u[10 + j] = UInt8(truncatingIfNeeded: node >> UInt64(40 - 8 * j))
                }
                out[k] = u
                t = t &+ 1
            }
        }

        private static func pack(_ addr: InlineArray<6, UInt8>) -> UInt64 {
            var v: UInt64 = 0
            for j in 0..<6 { v = v << 8 | UInt64(addr[j]) }
            return v
        }

        /// Registers an interface's address (`uuid_ether_add`): it goes
        /// after the others registered, ahead of a made-up one.
        public mutating func etherAdd(_ addr: InlineArray<6, UInt8>) throws(EtherError) {
            var allZero = true
            for j in 0..<6 where addr[j] != 0 { allZero = false }
            if addr[0] & 0x03 != 0 || allZero {
                throw .invalid
            }
            let a = Generator.pack(addr)
            var i = 0
            scan: while i < V1.nether {
                switch ether[i] {
                case .unique(let n) where n == a: throw .exists
                case .unique: i += 1
                default: break scan
                }
            }
            if i == V1.nether {
                throw .full
            }
            if case .random = ether[i], i < V1.nether - 1 {
                ether[i + 1] = ether[i]
            }
            ether[i] = .unique(a)
        }

        /// Forgets an interface's address (`uuid_ether_del`), the later ones
        /// moving up.
        public mutating func etherDel(_ addr: InlineArray<6, UInt8>) throws(EtherError) {
            let target = Node.unique(Generator.pack(addr))
            var found: Int? = nil
            var p = 0
            while p < V1.nether {
                guard case .unique = ether[p] else { break }
                if ether[p] == target {
                    found = p
                    break
                }
                p += 1
            }
            guard let i = found else { throw .absent }
            var j = i
            while j < V1.nether - 1 && ether[j] != .empty {
                ether[j] = ether[j + 1]
                j += 1
            }
            if j == V1.nether - 1 {
                ether[j] = .empty
            }
        }
    }

    /// Stores the low `width` bytes of `v` at `at` in the host's byte order.
    static func putNative(_ u: inout InlineArray<16, UInt8>, _ at: Int, _ v: UInt64, _ width: Int) {
        for k in 0..<width {
            #if _endian(little)
            u[at + k] = UInt8(truncatingIfNeeded: v >> UInt64(8 * k))
            #else
            u[at + k] = UInt8(truncatingIfNeeded: v >> UInt64(8 * (width - 1 - k)))
            #endif
        }
    }
}

extension V1.EtherError: DebugReportable {
    public func debugReport(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .invalid: out.write("Invalid")
        case .exists: out.write("Exists")
        case .full: out.write("Full")
        case .absent: out.write("Absent")
        }
    }
}
