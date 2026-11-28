// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/acpi-tables/src/dbg2.rs (9a63d8e).
//
// Debug Port Table 2 (Microsoft DBG2 specification).
//
// Differences from Rust: `dbg2::serial_ports(&Sdt)` is `serialPorts(_:)`, returning
// `SerialPorts`, whose `next()` throws (Lib.swift). After the one error the walk is
// over, as in Rust.

private let portTypeSerial: UInt16 = 0x8000
private let deviceMinLength = 22

/// The serial ports a DBG2 table lists, using each device's first address.
@_lifetime(copy t)
public func serialPorts(_ t: Sdt) -> SerialPorts {
    let b = t.bytes
    let state: SerialPorts.State
    if t.signature == .dbg2 {
        if let off32 = u32At(b, headerLength), let left = u32At(b, headerLength + 4) {
            if let off = Int(exactly: off32) {
                state = .walking(off: off, left: left)
            } else {
                state = .failed(.badLength(.dbg2))
            }
        } else {
            state = .failed(.badLength(.dbg2))
        }
    } else {
        state = .failed(.badSignature)
    }
    return SerialPorts(bytes: b, state: state)
}

/// Iterator returned by `serialPorts(_:)`. A malformed entry throws one error
/// and ends the walk.
public struct SerialPorts: ~Escapable {
    private let bytes: Span<UInt8>
    fileprivate var state: State

    fileprivate enum State {
        case walking(off: Int, left: UInt32)
        case failed(AcpiError?)
    }

    @_lifetime(copy bytes)
    fileprivate init(bytes: Span<UInt8>, state: State) {
        self.bytes = bytes
        self.state = state
    }

    /// The next serial port, `nil` at the end.
    ///
    /// - Throws: `.malformed` (or the GAS error) for a bad device entry,
    ///   `.badSignature` for a table that is not DBG2, `.badLength` if it has no
    ///   device list: once, and then the walk is over.
    public mutating func next() throws(AcpiError) -> SerialPort? {
        while true {
            switch state {
            case .failed(let e):
                state = .failed(nil)
                if let e { throw e }
                return nil
            case .walking(let off, let left):
                if left == 0 { return nil }
                do {
                    let (len, port) = try device(bytes, off)
                    // `device` checked that `off + len` is within the table.
                    state = .walking(off: off + len, left: left - 1)
                    if let port { return port }
                } catch {
                    state = .failed(error)
                }
            }
        }
    }
}

/// Parses the device information structure at `off`: its length, and the
/// serial port it describes if it is one.
private func device(_ b: Span<UInt8>, _ off: Int) throws(AcpiError) -> (Int, SerialPort?) {
    let bad = AcpiError.malformed(.dbg2DeviceEntry)
    guard off >= 0, let len16 = u16At(b, off + 1) else { throw bad }
    let len = Int(len16)
    let (end, overflow) = off.addingReportingOverflow(len)
    if len < deviceMinLength || overflow || end > b.count {
        throw bad
    }
    guard let entry = b.get(off, end) else { throw bad }
    let gasCount = entry[3]
    guard let portType = u16At(entry, 12), let subtype = u16At(entry, 14),
        let gasOffset = u16At(entry, 18)
    else { throw bad }
    if portType != portTypeSerial || gasCount == 0 {
        return (len, nil)
    }
    let base = try Gas(parsing: entry, at: Int(gasOffset))
    return (len, SerialPort(kind: UartKind(subtype: subtype), base: base))
}
