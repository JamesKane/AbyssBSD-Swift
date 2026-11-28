// SPDX-License-Identifier: BSD-2-Clause
// New: an Embedded client of Fmt (the driver's client check, Port.swift checkClients):
// kernel-style uses, which must reach neither ARC nor the allocator.
// expect: no-alloc
import Fmt

/// A stand-in console: kernel code's sinks look like this.
struct Console: TextOutput {
    mutating func write(utf8: Span<UInt8>) {
        for i in 0..<utf8.count { putByte(utf8[i]) }
    }
}
@inline(never) func putByte(_ b: UInt8) {}

enum Fault: Reportable {
    case unaligned(UInt64), outOfRange(index: Int, limit: Int)
    func report(to out: inout some TextOutput & ~Copyable) {
        switch self {
        case .unaligned(let a): out.write("unaligned access at "); out.write(a, .prefixedHex)
        case .outOfRange(let i, let n): out.write("index "); out.write(i); out.write(" out of range (limit "); out.write(n); out.write(")")
        }
    }
}

@c func fmtClientBoot(_ cpu: UInt32, _ top: UInt64, _ vector: UInt8) {
    var console = Console()
    let m: Message = "cpu \(cpu) up, stack at \(top, .prefixedHex(pad: 18)), vector \(vector, .upperHex(pad: 2))"
    console.write(m)
    console.write(Int64(-42), .decimal(pad: 5))
    console.write(UInt128(cpu) << 100, .hex)
}

@c func fmtClientFault(_ address: UInt64, _ index: Int) {
    var console = Console()
    let fault: Fault = index < 0 ? .unaligned(address) : .outOfRange(index: index, limit: 64)
    let m: LongMessage = "fault: \(fault); smp \(index > 1)"
    console.write(m)
    var buffer = TextBuffer<16>()
    buffer.write("truncated here, on purpose")
    buffer.write(to: &console)
}
