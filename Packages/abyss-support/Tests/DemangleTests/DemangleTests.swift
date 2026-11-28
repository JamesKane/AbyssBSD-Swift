// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust lib/demangle (9a63d8e): src/tests.rs's #[test]s, plus the golden
// vectors of Fixtures/ (README.md there). `writer_errors_propagate` has no Swift form: a
// `TextOutput` cannot fail (see Sources/Demangle/Demangle.swift).
import Fmt
import Foundation
import Testing

@testable import Demangle

private func dm(_ sym: [UInt8]) -> String {
    Demangled(sym).reportedText
}

private func dm(_ sym: String) -> String {
    dm(Array(sym.utf8))
}

private func raw(_ sym: [UInt8]) -> String {
    String(decoding: sym, as: UTF8.self).unicodeScalars.map { c -> Character in
        if c == "\u{FFFD}" || c.value < 0x20 || (c.value >= 0x7F && c.value <= 0x9F) { return "?" }
        return Character(c)
    }.map { String($0) }.joined()
}

private func raw(_ sym: String) -> String { raw(Array(sym.utf8)) }

private let allVectors: [(String, String)] = v0Compiler + v0Hand + v0Spec + legacy

@Test func v0CompilerVectors() {
    for (m, d) in v0Compiler { #expect(dm(m) == d, "\(m)") }
}

@Test func v0HandVectors() {
    for (m, d) in v0Hand + v0Spec { #expect(dm(m) == d, "\(m)") }
}

@Test func legacyVectors() {
    for (m, d) in legacy { #expect(dm(m) == d, "\(m)") }
}

@Test func displayAdapterMatches() {
    for (m, d) in allVectors { #expect(Demangled(Array(m.utf8)).reportedText == d) }
    // Rust: format!("[{:>6}]", Demangled(b"x")) == "[x]": the adapter ignores the width.
    #expect("[" + Demangled([0x78]).reportedText + "]" == "[x]")
}

@Test func prefixVariants() {
    #expect(dm("__RNvCs34uFkGXw8xg_1k5TABLE") == "k::TABLE")
    #expect(dm("__ZN1a1b17h0123456789abcdefE") == "a::b")
}

@Test func vendorSuffixesDropped() {
    #expect(dm("_RNvCs34uFkGXw8xg_1k5TABLE.llvm.8812") == "k::TABLE")
    #expect(dm("_RNvCs34uFkGXw8xg_1k5TABLE$foo") == "k::TABLE")
    #expect(dm("_ZN4core3fmt5write17h0123456789abcdefE.llvm.42") == "core::fmt::write")
}

@Test func legacyDetails() {
    // No hash: every element is shown.
    #expect(dm("_ZN3foo3barE") == "foo::bar")
    // A lone hash-looking element is the name itself.
    #expect(dm("_ZN17h0123456789abcdefE") == "h0123456789abcdef")
    // Not a hash (15 digits): kept.
    #expect(dm("_ZN1a16h0123456789abcdeE") == "a::h0123456789abcde")
    let elem = "_$LT$$u5b$T$u5d$$u20$as$u20$core..fmt..Debug$GT$$u7b$$u27$$u7d$$SP$$BP$$C$$LP$$RP$"
    let sym = "_ZN\(elem.utf8.count)\(elem)3fmt17h0123456789abcdefE"
    #expect(dm(sym) == "<[T] as core::fmt::Debug>{'}@*,()::fmt")
    #expect(dm("_ZN5a.b.c1dE") == "a.b.c::d")
}

@Test func nonRustSymbolsAreRaw() {
    let syms: [[UInt8]] = [
        Array("memcpy".utf8), [], Array("_R".utf8), Array("_ZN".utf8), Array("_ZN3foo3barEv".utf8),
        Array("_Z3foov".utf8), Array("_R0NvC1a1b".utf8), Array("_RNvCs34uFkGXw8xg_1k5TABLEgarbage".utf8),
        Array("_ZN3fooEjunk".utf8),
    ]
    for sym in syms { #expect(dm(sym) == raw(sym), "\(sym)") }
    #expect(dm([0x61, 0xFF, 0x62, 0xC3]) == "a?b?")
}

@Test func malformedV0IsNeverHalfPrinted() {
    // Each is a valid prefix followed by junk: output must be the raw bytes,
    // not "c::foo::<" followed by the raw bytes.
    let syms: [[UInt8]] = [
        Array("_RINvCs1a_1c3fooQ".utf8),
        Array("_RINvCs1a_1c3foohhh".utf8),
        Array("_RINvCs1a_1c3foohKj1".utf8),
        Array("_RINvCs1a_1c3fooKb2_E".utf8),
        Array("_RINvCs1a_1c3fooKcd800_E".utf8),
        Array("_RINvCs1a_1c3fooKjn1_E".utf8),
        Array("_RINvCs1a_1c3fooKeff_E".utf8),
        Array("_RINvCs1a_1c3fooKe6_E".utf8),
        Array("_RINvCs1a_1c3fooL0_E".utf8),
        Array("_RNvCs1a_1c4foo".utf8),
        Array("_RNvCs1a_1c3foo".utf8) + [0xFF],
    ]
    for sym in syms { #expect(dm(sym) == raw(sym), "\(sym)") }
    #expect(dm("_ZN3foo3$LTE") == raw("_ZN3foo3$LTE"))
    #expect(dm("_ZN3foo4$XX$E") == raw("_ZN3foo4$XX$E"))
    #expect(dm("_ZN03fooE") == raw("_ZN03fooE"))
}

@Test func controlCharactersAreReplaced() {
    #expect(dm("bad\u{1b}[2Jname\u{7f}") == "bad?[2Jname?")
    #expect(dm("_RNvCs1a_1c3a\u{1b}b") == "c::a?b")
    #expect(dm("_ZN3a\tbE") == "a?b")
    // Punycode decoding to C1 controls.
    #expect(dm("_RNvCs1a_1cu3a1b") == "c::??")
}

@Test func undecodablePunycodeIsShownEncoded() {
    // `9` decodes past the last code point.
    #expect(dm("_RNvCs1a_1cu5ab_99") == "c::punycode{ab-99}")
}

@Test func backrefsMustPointBackwards() {
    // B_ (offset 0) from offset 0, and forward references.
    #expect(dm("_RB_") == "_RB_")
    #expect(dm("_RNvB2_3foo") == "_RNvB2_3foo")
    #expect(dm("_RNvB_3foo") == "_RNvB_3foo")
    #expect(dm("_RNvBzzzzzzzzzzzzzzzzzzz_3foo") == raw("_RNvBzzzzzzzzzzzzzzzzzzz_3foo"))
}

/// Base-62 encoding of `n` as a backref operand.
private func b62(_ n: Int) -> String {
    let digits = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
    if n == 0 { return "_" }
    var n = n - 1
    var out: [UInt8] = []
    repeat {
        out.append(digits[n % 62])
        n /= 62
    } while n != 0
    out.reverse()
    out.append(0x5F)
    return String(decoding: out, as: UTF8.self)
}

@Test func exponentialBackrefsFallBackQuickly() {
    // Each tuple holds two backrefs to the previous one: 2^levels leaves.
    var body = "INvCs1a_1c3foo"
    var prev = body.utf8.count
    body += "ThhE"
    for _ in 0..<30 {
        let here = body.utf8.count
        body += "TB\(b62(prev))B\(b62(prev))E"
        prev = here
    }
    body += "E"
    let sym = "_R\(body)"
    #expect(dm(sym) == sym)

    // A few levels are fine.
    var body2 = "INvCs1a_1c3foo"
    var prev2 = body2.utf8.count
    body2 += "ThhE"
    for _ in 0..<2 {
        let here = body2.utf8.count
        body2 += "TB\(b62(prev2))B\(b62(prev2))E"
        prev2 = here
    }
    body2 += "E"
    #expect(
        dm("_R\(body2)")
            == "c::foo::<(u8, u8), ((u8, u8), (u8, u8)), (((u8, u8), (u8, u8)), ((u8, u8), (u8, u8)))>")
}

@Test func deepNestingFallsBack() {
    let sym = "_RINvCs1a_1c3foo" + String(repeating: "R", count: 10_000) + "hE"
    #expect(dm(sym) == sym)

    let ok = "_RINvCs1a_1c3foo" + String(repeating: "R", count: 20) + "hE"
    #expect(dm(ok) == "c::foo::<\(String(repeating: "&", count: 20))u8>")
}

@Test func manyBinderLifetimes() {
    // 30 bound lifetimes run past 'z into '_26 and beyond.
    let sym = "_RINvCs1a_1c3fooFG\(b62(29))RL0_hEuE"
    let out = dm(sym)
    #expect(out.hasPrefix("c::foo::<for<'a, 'b, "), "\(out)")
    #expect(out.contains("'z, '_26, '_27, '_28, '_29> fn(&'_29 u8)"), "\(out)")
    // A huge binder count is cut off by the work cap, not looped over.
    let huge = "_RINvCs1a_1c3fooFGzzzzzzzzzz_EuE"
    #expect(dm(huge) == raw(huge))
}

@Test func everyTruncationIsHandled() {
    for (m, _) in allVectors {
        let m = Array(m.utf8)
        for end in 0..<m.count {
            let out = dm(Array(m[..<end]))
            #expect(out.utf8.count <= maxOutput + m.count)
        }
    }
}

/// xorshift64*: deterministic, no dependencies.
private struct Rng {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 0x2545_F491_4F6C_DD1D
    }
    mutating func below(_ n: Int) -> Int {
        Int(next() % UInt64(n))
    }
}

private let mutationAlphabet = Array("_0123456789BCDEFGIKLMNOPQRSTUVXYZabcehjlmnpsuvxyz$.".utf8)

/// One mutated copy of `m`, as `random_mutations_are_handled` builds it.
private func mutate(_ m: [UInt8], _ rng: inout Rng) -> [UInt8] {
    var s = m
    for _ in 0...rng.below(4) {
        let at = rng.below(s.count + 1)
        let byte: UInt8 =
            rng.below(8) == 0 ? UInt8(rng.below(256)) : mutationAlphabet[rng.below(mutationAlphabet.count)]
        switch rng.below(3) {
        case 0 where at < s.count: s[at] = byte
        case 1 where at < s.count: s.remove(at: at)
        default: s.insert(byte, at: at)
        }
    }
    return s
}

/// One random byte string, as `random_bytes_are_handled` builds it.
private func randomBytes(_ rng: inout Rng) -> [UInt8] {
    let len = rng.below(48)
    var s: [UInt8] = []
    for _ in 0..<len { s.append(UInt8(rng.below(128))) }
    let prefix: [UInt8] = rng.below(2) == 0 ? Array("_R".utf8) : Array("_ZN".utf8)
    return prefix + s
}

@Test func randomMutationsAreHandled() {
    var rng = Rng(state: 0x9E37_79B9_7F4A_7C15)
    for (m, _) in allVectors {
        for _ in 0..<300 {
            let s = mutate(Array(m.utf8), &rng)
            #expect(dm(s).utf8.count <= maxOutput + s.count)
        }
    }
}

@Test func randomBytesAreHandled() {
    var rng = Rng(state: 42)
    for _ in 0..<20_000 { _ = dm(randomBytes(&rng)) }
}

// MARK: Golden vectors (Fixtures/README.md)

private func unhex(_ s: Substring) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

private func fixture(_ name: String) throws -> [[Substring]] {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "tsv", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
        .split(separator: "\n", omittingEmptySubsequences: true)
        .map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
}

private func utf8(_ s: String) -> [UInt8] { Array(s.utf8) }

@Test func demangleMatchesRustGoldenVectors() throws {
    let rows = try fixture("demangle-golden")
    #expect(allVectors.count == 77)
    var counts = [String: Int]()
    var mismatches: [String] = []

    // Mutations and random bytes replay the Rust generators in order, and are checked
    // against every 15th and 100th row of the file.
    var mutations: [Int: ([UInt8], [UInt8])] = [:]
    var rng = Rng(state: 0x9E37_79B9_7F4A_7C15)
    var k = 0
    for (m, _) in allVectors {
        for _ in 0..<300 {
            let s = mutate(Array(m.utf8), &rng)
            if k % 15 == 0 { mutations[k] = (s, []) }
            k += 1
        }
    }
    var bytes: [Int: [UInt8]] = [:]
    var rng2 = Rng(state: 42)
    for n in 0..<20_000 {
        let s = randomBytes(&rng2)
        if n % 100 == 0 { bytes[n] = s }
    }

    for row in rows where !row[0].hasPrefix("#") {
        let kind = String(row[0])
        counts[kind, default: 0] += 1
        let input: [UInt8]
        let want: [UInt8]
        switch kind {
        case "X":
            input = unhex(row[1])
            want = unhex(row[2])
        case "C":
            let sym = Array(allVectors[Int(row[1])!].0.utf8)
            input = Array(sym[..<Int(row[2])!])
            want = unhex(row[3])
        case "M":
            let key = Int(row[1])!
            input = unhex(row[2])
            want = unhex(row[3])
            if mutations[key]?.0 != input { mismatches.append("M \(key): input differs from replay") }
        case "B":
            let key = Int(row[1])!
            input = unhex(row[2])
            want = unhex(row[3])
            if bytes[key] != input { mismatches.append("B \(key): input differs from replay") }
        default:
            Issue.record("unknown row kind \(kind)")
            continue
        }
        let got = Array(dm(input).utf8)
        if got != want { mismatches.append("\(kind) \(input): want \(want), got \(got)") }
    }
    #expect(counts == ["X": 350, "C": 784, "M": 1540, "B": 200])
    #expect(mismatches.isEmpty, "\(mismatches.prefix(5))")
}

@Test func escapeTableMatchesRustEscapeDebug() throws {
    let rows = try fixture("escape-debug")
    var ranges: [(UInt32, UInt32)] = []
    var samples: [(UInt32, String)] = []
    var declared = 0
    for row in rows {
        switch row[0] {
        case "RANGES": declared = Int(row[1])!
        case "R": ranges.append((UInt32(row[1], radix: 16)!, UInt32(row[2], radix: 16)!))
        case "S": samples.append((UInt32(row[1], radix: 16)!, row.count > 2 ? String(row[2]) : ""))
        default: break
        }
    }
    #expect(declared == 907 && ranges.count == 907 && escapedRangeCount == 907)
    for (i, r) in ranges.enumerated() {
        #expect(escapedRanges[2 * i] == r.0 && escapedRanges[2 * i + 1] == r.1, "range \(i)")
    }
    #expect(!samples.isEmpty)
    // Each sampled code point as a one-character string constant: the writer must print what
    // `char::escape_debug` printed.
    var bad: [String] = []
    for (v, want) in samples {
        let scalar = try #require(Unicode.Scalar(v))
        let hex = String(scalar).utf8.map { String($0, radix: 16).count == 1 ? "0" + String($0, radix: 16) : String($0, radix: 16) }.joined()
        let got = dm("_RINvCs1a_1c3fooKe\(hex)_E")
        if got != "c::foo::<\"\(want)\">" { bad.append("U+\(String(v, radix: 16)): want \(want), got \(got)") }
    }
    #expect(bad.isEmpty, "\(bad.prefix(5))")

}
