// SPDX-License-Identifier: BSD-2-Clause
// New: tests for Fmt (docs/design/FMT.md §3). The integer cases are golden vectors from
// Rust's own format! (Fixtures/README.md); everything else is this module's behaviour.
import Fmt
import Foundation
import Testing

/// Rust's specifier grammar, as far as the baseline uses it: [<>][#][0][width][xXbo].
/// This mirrors FMT.md §2.2's mapping table, so the vectors check the table too.
func intFormat(rustSpec spec: Substring) -> IntFormat {
    var s = spec
    var f = IntFormat()
    if s.first == "<" { f.align = .left; s = s.dropFirst() } else if s.first == ">" { s = s.dropFirst() }
    if s.first == "#" { f.prefix = true; s = s.dropFirst() }
    if s.first == "0" { f.fill = .zero; s = s.dropFirst() }
    let digits = s.prefix(while: \.isNumber)
    f.width = Int(digits) ?? 0
    s = s.dropFirst(digits.count)
    switch s.first {
    case "x": f.radix = .hex
    case "X": f.radix = .hex; f.uppercase = true
    case "b": f.radix = .binary
    case "o": f.radix = .octal
    default: break
    }
    return f
}

func rendered<T: FixedWidthInteger>(_ v: T, _ f: IntFormat) -> String {
    var out = HostText()
    out.write(v, f)
    return out.string
}

@Test func integerFormatsMatchRust() throws {
    let url = try #require(Bundle.module.url(forResource: "int-formats", withExtension: "tsv", subdirectory: "Fixtures"))
    let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: true)
    #expect(lines.count == 3078)
    var mismatches: [String] = []
    for line in lines {
        let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
        try #require(cols.count == 4)
        let (type, value, spec, want) = (cols[0], String(cols[1]), cols[2], String(cols[3]))
        let f = intFormat(rustSpec: spec)
        let got: String? = switch type {
        case "u8": UInt8(value).map { rendered($0, f) }
        case "u16": UInt16(value).map { rendered($0, f) }
        case "u32": UInt32(value).map { rendered($0, f) }
        case "u64": UInt64(value).map { rendered($0, f) }
        case "u128": UInt128(value).map { rendered($0, f) }
        case "usize": UInt(value).map { rendered($0, f) }
        case "i8": Int8(value).map { rendered($0, f) }
        case "i16": Int16(value).map { rendered($0, f) }
        case "i32": Int32(value).map { rendered($0, f) }
        case "i64": Int64(value).map { rendered($0, f) }
        case "i128": Int128(value).map { rendered($0, f) }
        case "isize": Int(value).map { rendered($0, f) }
        default: nil
        }
        if got != want { mismatches.append("\(type) \(value) {:\(spec)}: want \"\(want)\", got \"\(got ?? "nil")\"") }
    }
    #expect(mismatches.isEmpty, "\(mismatches.count) mismatches, first: \(mismatches.prefix(5))")
}

@Test func presetsAreTheRustSpecs() {
    #expect(rendered(UInt32(0x2a), .prefixedHex(pad: 10)) == "0x0000002a")  // {:#010x}
    #expect(rendered(UInt8(0xab), .upperHex(pad: 2)) == "AB")               // {:02X}
    #expect(rendered(UInt64(0xffff_8000_0020_1000), .prefixedHex(pad: 18)) == "0xffff800000201000")
    #expect(rendered(Int32(-42), .decimal(pad: 5)) == "-0042")              // {:05}
    #expect(rendered(Int32(-42), .decimal(width: 6, align: .left)) == "-42   ")
    #expect(rendered(UInt8(5), .prefixedBinary(pad: 10)) == "0b00000101")
}

@Test func messagesInterpolateWithoutLosingText() {
    let cpu: UInt32 = 3
    let top: UInt64 = 0xffff_8000_0020_1000
    let m: Message = "cpu \(cpu) up, stack at \(top, .prefixedHex(pad: 18)), smp \(true)"
    #expect(m.string == "cpu 3 up, stack at 0xffff800000201000, smp true")
    #expect(!m.isTruncated)
    let literal: Message = "plain"
    #expect(literal.string == "plain")
    let empty: Message = ""
    #expect(empty.string == "" && empty.count == 0)
}

@Test func truncationEndsInAnEllipsisAtACharacterBoundary() {
    // 8 bytes: 5 kept + "…" (3 bytes) when cut.
    var b = TextBuffer<8>()
    b.write("abcdefghij")
    #expect(b.isTruncated)
    #expect(b.string == "abcde…")
    // Exactly full is not truncated.
    var full = TextBuffer<8>()
    full.write("abcdefgh")
    #expect(!full.isTruncated && full.string == "abcdefgh")
    // A 2-byte scalar straddling the cut point is dropped whole, not split.
    var utf = TextBuffer<8>()
    utf.write("abcdé123")  // é is 2 bytes, at offsets 4-5; the cut is at 5
    utf.write("more")
    #expect(utf.string == "abcd…")
}

struct Pair: Reportable {
    var a: Int, b: Int
    func report(to out: inout some TextOutput & ~Copyable) {
        out.write("Pair { a: "); out.write(a); out.write(", b: "); out.write(b); out.write(" }")
    }
}

@Test func reportablesAreDisplayAndDebug() {
    let p = Pair(a: 1, b: -2)
    #expect(p.reportedText == "Pair { a: 1, b: -2 }")
    let m: Message = "got \(p)"
    #expect(m.string == "got Pair { a: 1, b: -2 }")
}

@Test func otherSinks() {
    var counter = CountingOutput()
    counter.write("0x"); counter.write(UInt16(0xbeef), .hex)
    #expect(counter.count == 6)
    var bytes = UniqueArray<UInt8>()
    bytes.write("ok "); bytes.write(UInt8(7))
    var collected: [UInt8] = []
    for i in 0..<bytes.count { collected.append(bytes[i]) }
    #expect(String(decoding: collected, as: UTF8.self) == "ok 7")
    let name = Array("disk0".utf8)
    let m: Message = "\(utf8: name.span) ready"
    #expect(m.string == "disk0 ready")
}

// MARK: Added after the independent review (2026-11-28)

@Test func zeroFillIgnoresAlignmentAsRustDoes() {
    // format!("{:<05}", 42) == "00042": Rust's 0 flag overrides alignment.
    #expect(rendered(42, intFormat(rustSpec: "<05")) == "00042")
    #expect(rendered(Int8(-5), intFormat(rustSpec: "<05")) == "-0005")
    // Padding longer than the 16-byte chunk in write(repeating:count:).
    #expect(rendered(UInt8(7), .decimal(width: 40)) == String(repeating: " ", count: 39) + "7")
    #expect(rendered(UInt8(7), .hex(pad: 33)) == String(repeating: "0", count: 32) + "7")
    #expect(rendered(UInt16(0xab), .hex(width: 6, align: .left)) == "ab    ")       // {:<6x}
    #expect(rendered(UInt16(0o17), .octal(pad: 5)) == "00017")                    // {:05o}
    #expect(rendered(UInt16(0xab), .prefixedUpperHex(pad: 8)) == "0x0000AB")      // {:#08X}
}

@Test func smallBuffersAndWideScalarsAtTheCut() {
    var two = TextBuffer<2>()
    two.write("abc")
    #expect(two.isTruncated && two.string == "ab", "too small for the mark: keeps what fits, unmarked")
    // A 3-byte scalar (€, E2 82 AC) and a 4-byte one (😀) straddling the cut are dropped whole.
    var euro = TextBuffer<8>()
    euro.write("abcd€xyz")   // € at 4..<7; the cut is at 5
    #expect(euro.string == "abcd…")
    var emoji = TextBuffer<10>()
    emoji.write("abcdef😀zz") // 😀 at 6..<10; the cut is at 7
    #expect(emoji.string == "abcdef…")
    // Nothing more is taken once truncated, whatever writes it.
    var t = TextBuffer<6>()
    t.write("abcdefgh")
    t.write(Pair(a: 1, b: 2))
    t.write(UInt8(9))
    #expect(t.string == "abc…" && t.count == 6)
    // withBytes shows what write(to:) sends, without the mark.
    let kept = t.withBytes { span in span.count }
    #expect(kept == 3)
}

@Test func bufferOutputIsExactAndNeverMarks() {
    var storage = [UInt8](repeating: 0, count: 8)
    var span = storage.mutableSpan
    let fit = withBufferOutput(over: &span) { out in out.write("kern.os") }
    #expect(fit.count == 7 && !fit.truncated)
    let exact = withBufferOutput(over: &span) { out in out.write("12345678") }
    #expect(exact.count == 8 && !exact.truncated)
    let over = withBufferOutput(over: &span) { out in out.write("123456789"); out.write("more") }
    #expect(over.count == 8 && over.truncated)
    _ = consume span
    #expect(storage == Array("12345678".utf8), "no ellipsis, and no byte past the buffer")
    var nothing = [UInt8]()
    var empty = nothing.mutableSpan
    let none = withBufferOutput(over: &empty) { out in out.write("x") }
    #expect(none.count == 0 && none.truncated)
}

@Test func paddedTextCountsScalarsAndAlignsLikeRust() {
    var out = HostText()
    out.write("em0", width: 6)                 // {:6} on a &str pads right (left-aligned)
    out.write("|")
    out.write("lo0", width: 6, align: .right)  // {:>6}
    out.write("|")
    out.write("née", width: 5)                 // 3 scalars, 4 bytes: 2 spaces of padding
    out.write("|")
    out.write("longer-than-width", width: 4)   // written whole
    #expect(out.string == "em0   |   lo0|née  |longer-than-width")
    let name = Array("igb0".utf8)
    let m: Message = "\(utf8: name.span, width: 8)\(Pair(a: 1, b: 2), width: 24, align: .right)!"
    #expect(m.string == "igb0    " + "     Pair { a: 1, b: 2 }!")
    let s: Message = "\("x", width: 3)|"
    #expect(s.string == "x  |")
}

struct Flags: Reportable, DebugReportable {
    var bits: UInt32
    func report(to out: inout some TextOutput & ~Copyable) { out.write(bits, .prefixedHex) }
    func debugReport(to out: inout some TextOutput & ~Copyable) {
        out.write("Flags("); out.write(bits, .binary); out.write(")")
    }
}

@Test func debugReportsScalarsAndNestedMessages() {
    let f = Flags(bits: 5)
    #expect(f.reportedText == "0x5" && f.debugReportedText == "Flags(101)")
    let inner: Message = "inner \(1)"
    let m: Message = "\(f) \(debug: f) [\(inner)] \(scalar: "é")\(scalar: "€")\(scalar: "😀")"
    #expect(m.string == "0x5 Flags(101) [inner 1] é€😀")
    var many = UniqueArray<UInt8>()
    for _ in 0..<1000 { many.write("ab") }
    #expect(many.count == 2000)
}

@Test func bufferOutputCutsBytesNotScalars() {
    // A byte-copying fmt::Write into a 5-byte buffer keeps "ab" and two of "€"'s three bytes.
    var storage = [UInt8](repeating: 0, count: 5)
    var span = storage.mutableSpan
    let r = withBufferOutput(over: &span) { out in out.write("ab€c") }
    _ = consume span
    #expect(r.count == 5 && r.truncated)
    #expect(storage == [0x61, 0x62, 0xE2, 0x82, 0xAC])
    var small = [UInt8](repeating: 0, count: 4)
    var span2 = small.mutableSpan
    let r2 = withBufferOutput(over: &span2) { out in out.write("ab€") }
    _ = consume span2
    #expect(r2.count == 4 && r2.truncated && small == [0x61, 0x62, 0xE2, 0x82])
}
