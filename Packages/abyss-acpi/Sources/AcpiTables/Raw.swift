// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/acpi-tables/src/raw.rs (9a63d8e).
//
// Shared plumbing: bounds-checked field reads and the walk over the
// type/length-prefixed structure lists that MADT, SRAT, PPTT, and GTDT use.
//
// Differences from Rust: `Entries` is not an `Iterator`; `next()` throws its one
// error (Lib.swift). `Gas.parse` is `Gas(parsing:at:)`.

/// Fixed-offset reads from one structure; a read past its end is `err`.
struct Fields: ~Escapable {
    let b: Span<UInt8>
    private let err: AcpiError

    @_lifetime(copy b)
    init(_ b: Span<UInt8>, _ err: AcpiError) {
        self.b = b
        self.err = err
    }

    func u8(_ off: Int) throws(AcpiError) -> UInt8 {
        guard off >= 0, off < b.count else { throw err }
        return b[off]
    }

    func u16(_ off: Int) throws(AcpiError) -> UInt16 {
        guard let v = u16At(b, off) else { throw err }
        return v
    }

    func u32(_ off: Int) throws(AcpiError) -> UInt32 {
        guard let v = u32At(b, off) else { throw err }
        return v
    }

    func u64(_ off: Int) throws(AcpiError) -> UInt64 {
        guard let v = u64At(b, off) else { throw err }
        return v
    }

    func gas(_ off: Int) throws(AcpiError) -> Gas {
        do {
            return try Gas(parsing: b, at: off)
        } catch {
            throw err
        }
    }
}

/// One structure from a list: its offset in the table, type, and bytes
/// (header included).
struct Raw: ~Escapable {
    let off: Int
    let kind: UInt8
    let bytes: Span<UInt8>

    @_lifetime(copy bytes)
    init(off: Int, kind: UInt8, bytes: Span<UInt8>) {
        self.off = off
        self.kind = kind
        self.bytes = bytes
    }
}

/// How a list's structures state their length.
enum LenField: Equatable {
    /// A byte at offset 1 (MADT, SRAT, PPTT).
    case u8
    /// A little-endian `u16` at offset 1 (GTDT platform timers).
    case u16
}

/// Walks a structure list from `off` to the end of `bytes`, or for `left`
/// entries if a count is given. A structure whose length is shorter than its
/// header or runs past the table throws one `err` and ends the walk, so a
/// zero length cannot loop.
struct Entries: ~Escapable {
    private let bytes: Span<UInt8>
    private var off: Int
    private var left: UInt32?
    private let lenField: LenField
    private let err: AcpiError
    private var done = false

    @_lifetime(copy bytes)
    init(_ bytes: Span<UInt8>, off: Int, left: UInt32?, lenField: LenField, err: AcpiError) {
        self.bytes = bytes
        self.off = off
        self.left = left
        self.lenField = lenField
        self.err = err
    }

    /// A walk that throws `err` once: one entry expected in no bytes.
    @_lifetime(immortal)
    static func failed(_ err: AcpiError) -> Entries {
        Entries(Span<UInt8>(), off: 0, left: 1, lenField: .u8, err: err)
    }

    /// An empty walk.
    @_lifetime(immortal)
    static func empty(err: AcpiError) -> Entries {
        Entries(Span<UInt8>(), off: 0, left: 0, lenField: .u16, err: err)
    }

    @_lifetime(copy self)
    private func entry() -> Raw? {
        // `off` only grows by validated lengths, and starts as a table offset, so
        // `off + 1` and `off + len` cannot overflow; the checks keep it honest.
        guard off >= 0, off < bytes.count else { return nil }
        let kind = bytes[off]
        let len: Int
        let min: Int
        switch lenField {
        case .u8:
            guard off + 1 < bytes.count else { return nil }
            len = Int(bytes[off + 1])
            min = 2
        case .u16:
            guard let l = u16At(bytes, off + 1) else { return nil }
            len = Int(l)
            min = 3
        }
        if len < min { return nil }
        guard let slice = bytes.get(off, off + len) else { return nil }
        return Raw(off: off, kind: kind, bytes: slice)
    }

    /// The next structure, `nil` at the end.
    ///
    /// - Throws: `err`, once, for a malformed structure; the walk is then over.
    @_lifetime(copy self)
    mutating func next() throws(AcpiError) -> Raw? {
        if done { return nil }
        if let n = left {
            if n == 0 {
                done = true
                return nil
            }
            left = n - 1
        } else if off == bytes.count {
            done = true
            return nil
        }
        if let raw = entry() {
            off += raw.bytes.count
            return raw
        } else {
            done = true
            throw err
        }
    }
}
