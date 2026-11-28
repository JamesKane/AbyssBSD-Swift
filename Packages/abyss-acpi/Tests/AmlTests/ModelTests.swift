// SPDX-License-Identifier: BSD-2-Clause
// Ported from AbyssBSD-Rust lib/aml (9a63d8e): lib/aml#1 has no #[test]s of its own; these
// pin the behaviour of the slice's types (the cases are derived from the Rust source).
import Alloc
import Fmt
import Testing

@testable import Aml

private func path(_ s: String) -> AmlPath { try! AmlPath.parse(s) }
private func nm(_ s: String) -> NameString { try! NameString.parse(s) }
private func seg(_ s: String) -> NameSeg { NameSeg(padded: s)! }

// MARK: names

extension AmlSuite {
@Test func nameSegOrderAndBytes() {
    #expect(!(seg("_SB") < seg("PCI0")))
    #expect(seg("AAAA") < seg("AAAB"))
    #expect(seg("AAAZ") < seg("AABA"))
    #expect(NameSeg.root.reportedText == "\\___")
    #expect(NameSeg.root.bytes[0] == 0x5C)
    #expect(seg("PCI0")[3] == UInt8(ascii: "0"))
    #expect(NameSeg(bytes: InlineArray<4, UInt8>({ [0x80, 0x41, 0x41, 0x41][$0] })).reportedText == "????")
}

@Test func nameCharacterClasses() {
    #expect(isLeadChar(UInt8(ascii: "A")) && isLeadChar(UInt8(ascii: "Z")) && isLeadChar(UInt8(ascii: "_")))
    #expect(!isLeadChar(UInt8(ascii: "a")) && !isLeadChar(UInt8(ascii: "0")) && !isLeadChar(0x40) && !isLeadChar(0x5B))
    #expect(isNameChar(UInt8(ascii: "0")) && isNameChar(UInt8(ascii: "9")) && !isNameChar(0x2F) && !isNameChar(0x3A))
    for c in [UInt8(ascii: "\\"), UInt8(ascii: "^"), 0x2e, 0x2f, UInt8(ascii: "A"), UInt8(ascii: "_")] {
        #expect(startsNameString(c))
    }
    #expect(!startsNameString(UInt8(ascii: "0")) && !startsNameString(0))
}

@Test func nameStringRoundTrip() {
    check(nm("\\_SB.PCI0").reportedText == "\\_SB_.PCI0")
    check(nm("^^FOO").reportedText == "^^FOO_")
    check(nm("_STA").usesSearchRules)
    check(!nm("^_STA").usesSearchRules)
    check(!nm("\\_STA").usesSearchRules)
    check(!nm("A.B").usesSearchRules)
    check(nm("A.B") == nm("A___.B___"))
    check(nm("A.B").clone() == nm("A.B"))
    check(nm("A") != nm("^A"))
}

@Test func pathOrderingAndText() {
    check(path("\\_SB.PCI0").reportedText == "\\_SB_.PCI0")
    check(AmlPath().reportedText == "\\")
    check(AmlPath().last == nil)
    check(path("_SB.PCI0").last == seg("PCI0"))
    check(path("\\A") < path("\\A.B"))
    check(path("\\A.B") < path("\\B"))
    check(!(path("\\B") < path("\\A.B")))
    check(path("\\A.B") == path("A.B").clone())
    #expect(throws: AmlError.invalidName) { _ = try AmlPath.parse("^A") }
}

// MARK: values

@Test func integerWidth() {
    #expect(IntWidth.w32.ones == 0xffff_ffff && IntWidth.w64.ones == UInt64.max)
    #expect(IntWidth.w32.mask(0x1_2345_6789) == 0x2345_6789)
    #expect(IntWidth.w64.mask(0x1_2345_6789) == 0x1_2345_6789)
    #expect(IntWidth.w32.bytes == 4 && IntWidth.w64.bits == 64)
}

@Test func objectTypeCodes() {
    for code in 0...16 { #expect(ObjectType(rawValue: UInt8(code))?.rawValue == UInt8(code)) }
    #expect(ObjectType(rawValue: 17) == nil)
    #expect(Value.integer(1).objectType == .integer)
    #expect(Value.reference(Reference(.debug)).objectType == .uninitialized)
    #expect(Value.package(TryArray()).objectType == .package)
}

@Test func valueCloneIsDeepAndEqualityStructural() {
    var inner = TryArray<Value>()
    try! inner.tryAppend(.integer(7))
    try! inner.tryAppend(.string(unique(Array("hi".utf8))))
    try! inner.tryAppend(.name(Namespace.root, nm("FOO")))
    try! inner.tryAppend(.reference(Reference(.local(3, 1))))
    let v = Value.package(inner)
    let c = v.clone()
    check(v == c)
    check(v != .integer(7))
    check(Value.integer(1) != .integer(2))
    check(Value.string(unique([65])) != .buffer(tryBytes([65])))
    check(Reference(.local(3, 1)) != Reference(.arg(3, 1)))
    check(Reference(.local(3, 1)) != Reference(.local(4, 1)))
    check(Reference(.node(Namespace.root)).node == Namespace.root)
    check(Reference(.debug).node == nil)
    check(Reference(.temp(Boxed(.integer(1)))) == Reference(.temp(Boxed(.integer(1)))))
    check(Reference(.index(Boxed(.debug), 2)) == Reference(.index(Boxed(.debug), 2)))
    check(Reference(.index(Boxed(.debug), 2)) != Reference(.index(Boxed(.debug), 3)))
    check(Reference(.tempIndex(Boxed(.integer(1)), 0)).clone() == Reference(.tempIndex(Boxed(.integer(1)), 0)))
}

@Test func valueAccessors() {
    check(Value.integer(9).asInteger == 9)
    check(Value.uninitialized.asInteger == nil)
    let s = Value.string(unique([0x61, 0x62]))
    check(s.stringBytes?.count == 2)
    check(s.bufferBytes == nil)
    let b = Value.buffer(tryBytes([1, 2, 3]))
    check(b.bufferBytes?.count == 3)
    check(b.stringBytes == nil)
    var p = TryArray<Value>()
    try! p.tryAppend(.integer(1))
    let pv = Value.package(p)
    check(pv.packageElements?.count == 1)
    check(Value.integer(1).packageElements == nil)
}

@Test func conversionErrors() {
    #expect(throws: AmlError.typeMismatch) { try Value.uninitialized.toInteger(.w64) }
    #expect(throws: AmlError.typeMismatch) { _ = try Value.package(TryArray()).toBuffer(.w64) }
    #expect(throws: AmlError.typeMismatch) { _ = try Value.reference(Reference(.debug)).toAmlString(.w32) }
}

@Test func conversionExamples() throws {
    #expect(try Value.integer(0x1_0000_0001).toInteger(.w32) == 1)
    #expect(try Value.string(unique(Array("  0x1F".utf8))).toInteger(.w64) == 0x1F)
    #expect(try Value.buffer(tryBytes([1, 2, 3, 4, 5])).toInteger(.w32) == 0x0403_0201)
    #expect(bytes(try Value.integer(0x0102).toBuffer(.w32)) == [2, 1, 0, 0])
    #expect(bytes(try Value.string(unique([0x41])).toBuffer(.w64)) == [0x41, 0])
    #expect(bytes(try Value.integer(0xabc).toAmlString(.w32)) == Array("00000ABC".utf8))
    #expect(bytes(try Value.integer(0xabc).toAmlString(.w64)) == Array("0000000000000ABC".utf8))
    #expect(bytes(try Value.buffer(tryBytes([1, 0xab])).toAmlString(.w64)) == Array("0x01 0xAB".utf8))
    #expect(parseDecPrefix(Array("123x".utf8).span) == 123)
    #expect(parseDecPrefix(Array("18446744073709551617".utf8).span) == 1)
    #expect(bytes(stringFromBytes([0x41, 0xC3, 0xA9].span)) == [0x41, 0x3F, 0x3F])
    #expect(bytes(joinBytes([1, 22].span, ", ", hex: false)) == Array("1, 22".utf8))
}

// MARK: errors

@Test func errorTextTruncatesAndCompares() {
    let long = ErrorText(path("\\A.B.C.D.E.F.G.H.I.J.K.L.M.N.O.P.Q.R.S.T.U.V.W.X.Y.Z"))
    #expect(long.count == ErrorText.capacity)
    #expect(long[0] == UInt8(ascii: "\\"))
    #expect(ErrorText("abc") == ErrorText("abc"))
    #expect(ErrorText("abc") != ErrorText("abd"))
    #expect(ErrorText("abc") != ErrorText("ab"))
    #expect(AmlError.invalidValue("x") == AmlError.invalidValue("x"))
    #expect(AmlError.invalidValue("x") != AmlError.unsupported("x"))
    #expect(AmlError.invalidOpcode(0x5B01).reportedText == "InvalidOpcode(23297)")
    #expect(AmlError.host(.denied).reportedText == "Host(Denied)")
    #expect(AmlError.undefined("\\FOO").reportedText == "Undefined(\"\\\\FOO\")")
    var controlText = ErrorText()
    for byte: UInt8 in [0x09, 0x0D, 0x0A, 0x00, 0x01, 0x0F, 0x10, 0x1F, 0x7F, 0x22, 0x27] { controlText.write(byte: byte) }
    // Escapes: \t \r \n \0, control below and above 0x10, 0x7f, double quote, apostrophe.
    #expect(AmlError.undefined(controlText).reportedText
        == "Undefined(\"\\t\\r\\n\\0\\u{1}\\u{f}\\u{10}\\u{1f}\\u{7f}\\\"'\")")
    #expect(AmlError.invalidValue("field update rule").reportedText == "InvalidValue(\"field update rule\")")
}
}
