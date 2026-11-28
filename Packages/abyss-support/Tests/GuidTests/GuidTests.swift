// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust lib/guid (9a63d8e): lib.rs's #[test]s.
import Fmt
import Guid
import Testing

private let esp = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"

private func parseResult(_ s: String) -> Result<Guid, Guid.ParseError> {
    do throws(Guid.ParseError) { return .success(try Guid.parse(s)) } catch { return .failure(error) }
}

@Test func parseAndDisplayRoundTrip() {
    let g = Guid.mustParse(esp)
    #expect(g.reportedText == esp)
    #expect(parseResult(esp.lowercased()) == .success(g))
}

@Test func uefiEncodingIsMixedEndian() {
    let g = Guid.mustParse(esp)
    let bytes = g.uefiBytes
    let expected: [UInt8] = [
        0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11, 0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E,
        0xC9, 0x3B,
    ]
    for i in 0..<16 { #expect(bytes[i] == expected[i]) }
    #expect(Guid(uefiBytes: bytes) == g)
}

@Test func rejectsMalformed() {
    #expect(parseResult("short") == .failure(.length))
    #expect(parseResult("C12A7328_F81F-11D2-BA4B-00A0C93EC93B") == .failure(.separator))
    #expect(parseResult("G12A7328-F81F-11D2-BA4B-00A0C93EC93B") == .failure(.digit))
}

@Test func rejectsEachSeparatorAndNibble() {
    let base = Array(esp.utf8)
    func with(_ i: Int, _ c: Character) -> String {
        var b = base
        b[i] = c.asciiValue!
        return String(decoding: b, as: UTF8.self)
    }
    for i in [8, 13, 18, 23] {
        #expect(parseResult(with(i, "0")) == .failure(.separator))
        #expect(parseResult(with(i, "_")) == .failure(.separator))
    }
    // Both nibbles of the first byte and the last, and the characters just outside each range.
    for i in [0, 1, 35, 34, 9, 14, 24] {
        for c in ["/", ":", "@", "G", "`", "g", "-", " "] as [Character] {
            #expect(parseResult(with(i, c)) == .failure(.digit))
        }
        for c in ["0", "9", "a", "f", "A", "F"] as [Character] {
            #expect((try? Guid.parse(with(i, c))) != nil)
        }
    }
    // 35 characters plus one two-byte character is 36 bytes.
    #expect(parseResult("é" + String(esp.dropFirst(2))) == .failure(.digit))
    #expect(parseResult(String(esp.dropLast())) == .failure(.length))
    #expect(parseResult(esp + "0") == .failure(.length))
}

@Test func v8SetsVersionAndVariant() {
    let g = Guid.v8(fromBytes: InlineArray<16, UInt8>(repeating: 0xff))
    let s = Array(g.reportedText.utf8)
    #expect(s[14] == UInt8(ascii: "8"))
    #expect(s[19] == UInt8(ascii: "B"))
}

private func be(_ b: [UInt8]) -> Guid {
    var a = InlineArray<16, UInt8>(repeating: 0)
    for i in 0..<16 { a[i] = b[i] }
    return Guid(beBytes: a)
}

// Not Rust #[test]s: coverage for the hand-written parts of the port.

@Test func fieldInitAgreesWithTheTextAndBothByteEncodings() {
    let g = Guid(
        data1: 0xC12A_7328, data2: 0xF81F, data3: 0x11D2,
        data4: [0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B])
    #expect(g == Guid.mustParse(esp))
    #expect(g.reportedText == esp)
    let textual: [UInt8] = [
        0xC1, 0x2A, 0x73, 0x28, 0xF8, 0x1F, 0x11, 0xD2, 0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E,
        0xC9, 0x3B,
    ]
    #expect(be(textual) == g)
    let u = g.uefiBytes
    #expect(Guid(uefiBytes: u) == g)
    // data4 keeps its byte order in the UEFI form.
    for i in 8..<16 { #expect(u[i] == textual[i]) }
    // A non-palindromic data4 with high bits set round-trips.
    let h = Guid(
        data1: 0x0102_0304, data2: 0x0506, data3: 0x0708,
        data4: [0x80, 0x01, 0xFE, 0x7F, 0x00, 0xFF, 0x10, 0x20])
    #expect(h.reportedText == "01020304-0506-0708-8001-FE7F00FF1020")
    #expect(Guid(uefiBytes: h.uefiBytes) == h)
    #expect(Guid.nil == Guid(data1: 0, data2: 0, data3: 0, data4: InlineArray(repeating: 0)))
    #expect(Guid.nil.reportedText == "00000000-0000-0000-0000-000000000000")
}

@Test func orderingIsFieldsThenData4Bytewise() {
    // For each byte position p: a < b when they differ first at p, whatever
    // follows (Rust's derived Ord over data1, data2, data3, data4 bytes).
    for p in 0..<16 {
        var a = [UInt8](repeating: 0, count: 16)
        var b = [UInt8](repeating: 0, count: 16)
        a[p] = 0x01
        b[p] = 0x02
        for q in (p + 1)..<16 {
            a[q] = 0xFF
            b[q] = 0x00
        }
        let ga = be(a)
        let gb = be(b)
        #expect(ga < gb, "byte \(p)")
        #expect(!(gb < ga), "byte \(p)")
        #expect(!(ga < ga))
        // Across the 0x7f / 0x80 boundary the order is unsigned.
        a[p] = 0x7F
        b[p] = 0x80
        #expect(be(a) < be(b), "byte \(p) unsigned")
    }
    #expect(Guid.nil < be([UInt8](repeating: 0xFF, count: 16)))
    #expect(Guid.nil <= Guid.nil)
}

@Test func debugReports() {
    #expect(Guid.mustParse(esp).debugReportedText == "Guid(\(esp))")
    #expect(Guid.ParseError.length.debugReportedText == "Length")
    #expect(Guid.ParseError.separator.debugReportedText == "Separator")
    #expect(Guid.ParseError.digit.debugReportedText == "Digit")
}
