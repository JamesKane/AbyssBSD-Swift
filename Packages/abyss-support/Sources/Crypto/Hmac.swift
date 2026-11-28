// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/crypto/src/hmac.rs (9a63d8e).
//
// HMAC (RFC 2104) over any `Hash`.
//
// The keyed inner and outer states are computed once, so a MAC per TLS
// record starts from clones of them.
//
// Differences from Rust:
// - The module is the caseless enum `Hmac`, with `Hmac.Key<H>` and `Hmac.Mac<H>`.
//   `Key::new` is `init(key:)`.
// - Rust returns `H::Digest`; Swift's `Hash` has no digest type, so `Mac.finish(into:)` and
//   `Key.mac(_:into:)` write the first `H.digestLength` bytes of a `MutableSpan`
//   (the digest must fit in 64 bytes, which holds for every `Hash` here).
// - The derived-by-hand `Debug` impls are dropped (see Crypto.swift).

/// HMAC.
public enum Hmac {
    /// A key's precomputed inner and outer hash states.
    public struct Key<H: Hash> {
        var inner: H
        var outer: H

        /// The states for `key`; a key longer than the block is hashed first.
        public init(key: Span<UInt8>) {
            var k = InlineArray<128, UInt8>(repeating: 0)
            if key.count > H.blockLength {
                var h = H()
                h.update(key)
                var km = k.mutableSpan
                h.finish(into: &km)
            } else {
                var i = 0
                while i < key.count {
                    k[i] = key[i]
                    i += 1
                }
            }
            var pad = InlineArray<128, UInt8>(repeating: 0)
            var inner = H()
            var i = 0
            while i < H.blockLength {
                pad[i] = k[i] ^ 0x36
                i += 1
            }
            inner.update(pad.span.extracting(0..<H.blockLength))
            var outer = H()
            i = 0
            while i < H.blockLength {
                pad[i] = k[i] ^ 0x5c
                i += 1
            }
            outer.update(pad.span.extracting(0..<H.blockLength))
            wipe(&k, to: InlineArray(repeating: 0))
            wipe(&pad, to: InlineArray(repeating: 0))
            self.inner = inner
            self.outer = outer
        }

        /// Starts a MAC.
        public func start() -> Mac<H> {
            Mac(inner: inner, outer: outer)
        }

        /// The MAC of `data`, into the first `H.digestLength` bytes of `out`.
        public func mac(_ data: Span<UInt8>, into out: inout MutableSpan<UInt8>) {
            var m = start()
            m.update(data)
            m.finish(into: &out)
        }
    }

    /// A MAC in progress.
    public struct Mac<H: Hash> {
        var inner: H
        var outer: H

        public mutating func update(_ data: Span<UInt8>) {
            inner.update(data)
        }

        public consuming func finish(into out: inout MutableSpan<UInt8>) {
            var d = InlineArray<64, UInt8>(repeating: 0)
            var dm = d.mutableSpan
            inner.finish(into: &dm)
            outer.update(d.span.extracting(0..<H.digestLength))
            outer.finish(into: &out)
        }
    }
}
