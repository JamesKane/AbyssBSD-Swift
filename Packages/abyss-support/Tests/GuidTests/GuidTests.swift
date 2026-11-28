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

@Test func v8SetsVersionAndVariant() {
    let g = Guid.v8(fromBytes: InlineArray<16, UInt8>(repeating: 0xff))
    let s = Array(g.reportedText.utf8)
    #expect(s[14] == UInt8(ascii: "8"))
    #expect(s[19] == UInt8(ascii: "B"))
}
