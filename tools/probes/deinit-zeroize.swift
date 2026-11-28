// SPDX-License-Identifier: BSD-2-Clause
// Probe: which spellings of "zero a secret on drop" really zero it (PORTING_SPEC §4.4).
// Host cases (C, D, E) print one verdict line each; A and B must FAIL to compile (negative
// controls); F and G compile to Embedded -Osize objects whose disassembly run.sh inspects.
//
//   A  assign a field in a ~Copyable struct's deinit        -> error: 'self' is immutable
//   B  call a mutating method in deinit                     -> error: cannot use mutating member
//   C  field wrapper whose deinit stores through Atomic     -> original heap bytes unchanged
//   D  `consuming func finish()` that wipes                 -> heap bytes unchanged
//   E  `mutating func zeroize()` on heap storage            -> wiped (positive control)
//   F  plain / @inline(never) wipe of a dying stack local   -> zeroing stores absent from the object
//   G  @inline(never) @_optimize(none) wipe of same         -> call present (positive control)
#if CASE_A || CASE_B
struct K: ~Copyable {
    var n: UInt64 = 7
    mutating func wipe() { n = 0 }
  #if CASE_A
    deinit { n = 0 }
  #else
    deinit { wipe() }
  #endif
}
@main struct M { static func main() { let k = K(); _ = k.n } }

#elseif CASE_F || CASE_G
public struct Key: ~Copyable {
    var k: InlineArray<32, UInt8>
    var n: UInt64
    init(_ key: borrowing InlineArray<32, UInt8>) { k = copy key; n = 3 }
    @inline(never) mutating func mix(_ d: inout MutableSpan<UInt8>) {
        var i = 0
        while i < d.count { d[i] ^= k[i & 31]; n &+= UInt64(d[i]); i += 1 }
    }
  #if CASE_F
    mutating func zeroPlain() { k = .init(repeating: 0); n = 0 }
    @inline(never) mutating func zeroNoInline() { k = .init(repeating: 0); n = 0 }
  #else
    @inline(never) @_optimize(none) mutating func zeroOptNone() { k = .init(repeating: 0); n = 0 }
  #endif
}
// run.sh disassembles the seal* functions by name and looks for a call to zero* or a store of 0.
  #if CASE_F
@inline(never) public func sealPlain(_ key: borrowing InlineArray<32, UInt8>, _ d: inout MutableSpan<UInt8>) -> UInt64 {
    var s = Key(key); s.mix(&d); let r = s.n; s.zeroPlain(); return r
}
@inline(never) public func sealNoInline(_ key: borrowing InlineArray<32, UInt8>, _ d: inout MutableSpan<UInt8>) -> UInt64 {
    var s = Key(key); s.mix(&d); let r = s.n; s.zeroNoInline(); return r
}
  #else
@inline(never) public func sealOptNone(_ key: borrowing InlineArray<32, UInt8>, _ d: inout MutableSpan<UInt8>) -> UInt64 {
    var s = Key(key); s.mix(&d); let r = s.n; s.zeroOptNone(); return r
}
  #endif

#else  // host-run cases C, D, E
import Synchronization
@_silgen_name("putchar") func putchar(_: Int32) -> Int32
func out(_ s: StaticString) { var i = 0; while i < s.utf8CodeUnitCount { _ = unsafe putchar(Int32(s.utf8Start[i])); i += 1 } }

@inline(never) func countLeft(_ p: UnsafeRawPointer, _ n: Int) -> Int {
    var c = 0, i = 0
    while i < n { if unsafe p.load(fromByteOffset: i, as: UInt8.self) == 0xAA { c += 1 }; i += 1 }
    return c
}

// C: the wrapper's deinit zeroes through Atomic, but deinit runs on a moved copy.
struct A1: ~Copyable {
    let w = Atomic<UInt64>(0xAAAAAAAAAAAAAAAA)
    deinit { w.store(0, ordering: .sequentiallyConsistent) }
}
struct OwnerA: ~Copyable { var pad: UInt64 = 1; var k = A1(); var tail: UInt64 = 2 }

// D, E: a key with a consuming and a mutating wipe.
struct Key: ~Copyable {
    var k: InlineArray<32, UInt8>
    var n: UInt64
    init() { k = .init(repeating: 0xAA); n = 3 }
    mutating func zeroize() { k = .init(repeating: 0); n = 0 }
    consuming func finish() -> UInt64 { let r = n; zeroize(); return r }
}

@main struct M { static func main() {
#if CASE_C
    let p = UnsafeMutablePointer<OwnerA>.allocate(capacity: 1)
    unsafe p.initialize(to: OwnerA())
    let n = MemoryLayout<OwnerA>.size
    let before = unsafe countLeft(UnsafeRawPointer(p), n)
    unsafe p.deinitialize(count: 1)
    let after = unsafe countLeft(UnsafeRawPointer(p), n)
    out(after == before ? "C: original heap bytes unchanged after destroy (deinit wipe ineffective)\n"
                        : "C: heap bytes changed (deinit wipe effective)\n")
#elseif CASE_D
    let p = UnsafeMutablePointer<Key>.allocate(capacity: 1)
    unsafe p.initialize(to: Key())
    _ = unsafe p.move().finish()
    let left = unsafe countLeft(UnsafeRawPointer(p), 32)
    out(left == 32 ? "D: heap bytes unchanged (consuming wipe hit a copy)\n" : "D: heap bytes changed (consuming wipe reached the original)\n")
#elseif CASE_E
    let p = UnsafeMutablePointer<Key>.allocate(capacity: 1)
    unsafe p.initialize(to: Key())
    unsafe p.pointee.zeroize()
    unsafe p.deinitialize(count: 1)
    let left = unsafe countLeft(UnsafeRawPointer(p), 32)
    out(left == 0 ? "E: wiped (mutating zeroize reached the storage)\n" : "E: KEY BYTES LEFT\n")
#endif
} }
#endif
