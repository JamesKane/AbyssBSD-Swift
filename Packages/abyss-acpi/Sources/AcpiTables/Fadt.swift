// SPDX-License-Identifier: BSD-2-Clause
// Port of AbyssBSD-Rust lib/acpi-tables/src/fadt.rs (9a63d8e).
//
// Fixed ACPI Description Table (ACPI 6.5 §5.2.9): where the fixed hardware
// registers, the FACS, and the DSDT are.
//
// Older revisions are shorter; every accessor returns `nil` for a field the
// table is too short to hold. Where the table has both a 64-bit `X_` field
// and its 32-bit predecessor, a nonzero `X_` field wins.
//
// Behavior reference: `sys/dev/acpica/acpi.c`, `sys/dev/acpica/acpi_timer.c`.
//
// Differences from Rust: `parse` is `Fadt(parsing:)`; the `Option`-returning
// accessors are computed properties (`facs`, `pmTimer`, `flags`, ...), and
// `acpi_enable_disable` is `acpiEnableDisable`. `FadtFlags`, `IapcBootArch` and
// `ArmBootArch` take `rawValue`, and their `const fn` bit tests are computed
// properties. `persistent_cpu_caches`' four-arm `match` is the two-bit field itself.

private let firmwareCtrl = 36
private let dsdtOffset = 40
private let preferredPmProfileOffset = 45
private let sciInt = 46
private let smiCmd = 48
private let acpiEnable = 52
private let acpiDisable = 53
private let pm1aEvtBlk = 56
private let pm1bEvtBlk = 60
private let pm1aCntBlk = 64
private let pm1bCntBlk = 68
private let pm2CntBlk = 72
private let pmTmrBlk = 76
private let gpe0Blk = 80
private let gpe1Blk = 84
private let pm1EvtLen = 88
private let pm1CntLen = 89
private let pm2CntLen = 90
private let pmTmrLen = 91
private let gpe0BlkLen = 92
private let gpe1BlkLen = 93
private let gpe1BaseOffset = 94
private let centuryOffset = 108
private let iapcBootArchOffset = 109
private let flagsOffset = 112
private let resetReg = 116
private let resetValue = 128
private let armBootArchOffset = 129
private let minorVersionOffset = 131
private let xFirmwareCtrl = 132
private let xDsdt = 140
private let xPm1aEvtBlk = 148
private let xPm1bEvtBlk = 160
private let xPm1aCntBlk = 172
private let xPm1bCntBlk = 184
private let xPm2CntBlk = 196
private let xPmTmrBlk = 208
private let xGpe0Blk = 220
private let xGpe1Blk = 232
private let sleepControlReg = 244
private let sleepStatusReg = 256
private let hypervisorVendorOffset = 268

/// A parsed FADT.
public struct Fadt: ~Escapable {
    private let bytes: Span<UInt8>

    /// Parses a FADT (signature `FACP`). Any length is accepted; fields past the
    /// end read as `nil`.
    ///
    /// - Throws: `.badSignature` for another table.
    @_lifetime(copy t)
    public init(parsing t: Sdt) throws(AcpiError) {
        if t.signature != .facp {
            throw .badSignature
        }
        bytes = t.bytes
    }
}

/// The ACPI PM timer.
public struct PmTimer: Equatable, Sendable {
    /// The counter register.
    public var block: Gas
    /// Counter width: 24 or 32 bits (`TMR_VAL_EXT`).
    public var bits: UInt8

    public init(block: Gas, bits: UInt8) {
        self.block = block
        self.bits = bits
    }
}

/// The reset register and the value that resets the system when written.
public struct ResetRegister: Equatable, Sendable {
    /// The register.
    public var register: Gas
    /// The value to write.
    public var value: UInt8

    public init(register: Gas, value: UInt8) {
        self.register = register
        self.value = value
    }
}

extension Fadt {
    private func u8(_ off: Int) -> UInt8? {
        guard off >= 0, off < bytes.count else { return nil }
        return bytes[off]
    }

    private func u16(_ off: Int) -> UInt16? {
        u16At(bytes, off)
    }

    private func u32(_ off: Int) -> UInt32? {
        u32At(bytes, off)
    }

    private func gas(_ off: Int) -> Gas? {
        guard let g = try? Gas(parsing: bytes, at: off), g.address != 0 else { return nil }
        return g
    }

    /// An address preferring the 64-bit field, ignoring zeros.
    private func address(_ x: Int, _ legacy: Int) -> UInt64? {
        if let a = u64At(bytes, x), a != 0 { return a }
        if let a = u32(legacy), a != 0 { return UInt64(a) }
        return nil
    }

    /// A register block preferring the `X_` GAS, else the 32-bit I/O port
    /// with its length byte (in bytes).
    private func block(_ x: Int, _ legacy: Int, _ len: Int) -> Gas? {
        if let g = gas(x) { return g }
        guard let port = u32(legacy), port != 0, let lenBytes = u8(len) else { return nil }
        return Gas(
            space: .io,
            // `saturating_mul(8)`
            bitWidth: UInt8(clamping: Int(lenBytes) * 8),
            bitOffset: 0,
            accessSize: 0,
            address: UInt64(port))
    }

    /// The table revision (the FADT major version).
    public var majorVersion: UInt8 {
        u8(8) ?? 0
    }

    /// The FADT minor version (ACPI 5.1, FADT revision 5). Before that the
    /// byte is reserved, so a revision 4 FADT (the Mac Pro (Late 2013)'s)
    /// has none, whatever the byte holds.
    public var minorVersion: UInt8? {
        if majorVersion < 5 {
            return nil
        }
        guard let v = u8(minorVersionOffset) else { return nil }
        return v & 0xf
    }

    /// Physical address of the FACS.
    public var facs: UInt64? {
        address(xFirmwareCtrl, firmwareCtrl)
    }

    /// Physical address of the DSDT.
    public var dsdt: UInt64? {
        address(xDsdt, dsdtOffset)
    }

    /// Preferred power management profile (0 unspecified, 1 desktop,
    /// 2 mobile, 3 workstation, 4 enterprise server, …).
    public var preferredPmProfile: UInt8? {
        u8(preferredPmProfileOffset)
    }

    /// The SCI interrupt: an 8259 IRQ on PC-AT systems, else a GSI.
    public var sciInterrupt: UInt16? {
        u16(sciInt)
    }

    /// The SMI command port, or `nil` if zero (no SMM, or hardware-reduced).
    public var smiCommandPort: UInt32? {
        guard let p = u32(smiCmd), p != 0 else { return nil }
        return p
    }

    /// The values to write to the SMI command port to enable and disable
    /// ACPI mode.
    public var acpiEnableDisable: (enable: UInt8, disable: UInt8)? {
        guard let e = u8(acpiEnable), let d = u8(acpiDisable) else { return nil }
        return (e, d)
    }

    /// `PM1a` event register block.
    public var pm1aEventBlock: Gas? {
        block(xPm1aEvtBlk, pm1aEvtBlk, pm1EvtLen)
    }

    /// `PM1b` event register block.
    public var pm1bEventBlock: Gas? {
        block(xPm1bEvtBlk, pm1bEvtBlk, pm1EvtLen)
    }

    /// `PM1a` control register block.
    public var pm1aControlBlock: Gas? {
        block(xPm1aCntBlk, pm1aCntBlk, pm1CntLen)
    }

    /// `PM1b` control register block.
    public var pm1bControlBlock: Gas? {
        block(xPm1bCntBlk, pm1bCntBlk, pm1CntLen)
    }

    /// PM2 control register block.
    public var pm2ControlBlock: Gas? {
        block(xPm2CntBlk, pm2CntBlk, pm2CntLen)
    }

    /// The PM timer, with its width from `TMR_VAL_EXT`.
    public var pmTimer: PmTimer? {
        guard let block = block(xPmTmrBlk, pmTmrBlk, pmTmrLen) else { return nil }
        let ext = flags?.tmrValExt ?? false
        return PmTimer(block: block, bits: ext ? 32 : 24)
    }

    /// General-purpose event 0 register block.
    public var gpe0Block: Gas? {
        block(xGpe0Blk, gpe0Blk, gpe0BlkLen)
    }

    /// General-purpose event 1 register block.
    public var gpe1Block: Gas? {
        block(xGpe1Blk, gpe1Blk, gpe1BlkLen)
    }

    /// PM1 event block length in bytes (status plus enable halves).
    public var pm1EventLength: UInt8? {
        u8(pm1EvtLen)
    }

    /// PM1 control block length in bytes.
    public var pm1ControlLength: UInt8? {
        u8(pm1CntLen)
    }

    /// GPE0 block length in bytes (status plus enable halves). Lengths
    /// above 31 bytes cannot be expressed in a GAS bit width, so callers
    /// sizing GPE blocks should use this.
    public var gpe0Length: UInt8? {
        u8(gpe0BlkLen)
    }

    /// GPE1 block length in bytes.
    public var gpe1Length: UInt8? {
        u8(gpe1BlkLen)
    }

    /// The GPE number of the first GPE1 event.
    public var gpe1Base: UInt8? {
        u8(gpe1BaseOffset)
    }

    /// The RTC CMOS index of the century byte, or `nil` if zero.
    public var century: UInt8? {
        guard let c = u8(centuryOffset), c != 0 else { return nil }
        return c
    }

    /// Fixed feature flags.
    public var flags: FadtFlags? {
        guard let v = u32(flagsOffset) else { return nil }
        return FadtFlags(rawValue: v)
    }

    /// IA-PC boot architecture flags (ACPI 2.0).
    public var iapcBootArch: IapcBootArch? {
        guard let v = u16(iapcBootArchOffset) else { return nil }
        return IapcBootArch(rawValue: v)
    }

    /// Arm boot architecture flags (ACPI 5.1).
    public var armBootArch: ArmBootArch? {
        guard let v = u16(armBootArchOffset) else { return nil }
        return ArmBootArch(rawValue: v)
    }

    /// The reset register, if `RESET_REG_SUP` says it is supported.
    public var resetRegister: ResetRegister? {
        guard let f = flags, f.resetRegSup else { return nil }
        guard let register = gas(resetReg), let value = u8(resetValue) else { return nil }
        return ResetRegister(register: register, value: value)
    }

    /// The sleep control register (hardware-reduced systems, ACPI 5.0).
    public var sleepControlRegister: Gas? {
        gas(sleepControlReg)
    }

    /// The sleep status register (hardware-reduced systems, ACPI 5.0).
    public var sleepStatusRegister: Gas? {
        gas(sleepStatusReg)
    }

    /// The hypervisor vendor identity (ACPI 6.0), or `nil` if zero.
    public var hypervisorVendor: UInt64? {
        guard let v = u64At(bytes, hypervisorVendorOffset), v != 0 else { return nil }
        return v
    }
}

/// FADT fixed feature flags (ACPI 6.5 Table 5.10).
public struct FadtFlags: Equatable, Sendable {
    public var rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    private func bit(_ n: UInt32) -> Bool {
        rawValue & (1 << n) != 0
    }

    /// WBINVD works correctly.
    public var wbinvd: Bool { bit(0) }

    /// WBINVD flushes but does not invalidate.
    public var wbinvdFlush: Bool { bit(1) }

    /// C1 is supported on all processors.
    public var procC1: Bool { bit(2) }

    /// C2 works on multiprocessor systems.
    public var pLvl2Up: Bool { bit(3) }

    /// The power button is a control method device, not fixed hardware.
    public var pwrButton: Bool { bit(4) }

    /// The sleep button is a control method device, or absent.
    public var slpButton: Bool { bit(5) }

    /// RTC wake status is not in the fixed register space.
    public var fixRtc: Bool { bit(6) }

    /// The RTC alarm can wake from S4.
    public var rtcS4: Bool { bit(7) }

    /// The PM timer is 32 bits wide (else 24).
    public var tmrValExt: Bool { bit(8) }

    /// The system supports docking.
    public var dckCap: Bool { bit(9) }

    /// The reset register is supported.
    public var resetRegSup: Bool { bit(10) }

    /// No internal expansion capabilities; the case is sealed.
    public var sealedCase: Bool { bit(11) }

    /// No local input or output devices.
    public var headless: Bool { bit(12) }

    /// A processor native instruction must follow writing `SLP_TYP`.
    public var cpuSwSlp: Bool { bit(13) }

    /// `PCIEXP_WAKE_STS` and `PCIEXP_WAKE_DIS` are supported.
    public var pciExpWak: Bool { bit(14) }

    /// Use the platform clock, not the processor's TSC, for timekeeping.
    public var usePlatformClock: Bool { bit(15) }

    /// `RTC_STS` is valid after waking from S4.
    public var s4RtcStsValid: Bool { bit(16) }

    /// Remote power-on is supported.
    public var remotePowerOnCapable: Bool { bit(17) }

    /// Local APICs must use cluster destination mode.
    public var forceApicClusterModel: Bool { bit(18) }

    /// Local APICs must use physical destination mode.
    public var forceApicPhysicalDestinationMode: Bool { bit(19) }

    /// The hardware-reduced ACPI model: no fixed hardware, no legacy
    /// register blocks.
    public var hwReducedAcpi: Bool { bit(20) }

    /// Low-power S0 idle is at least as good as S3.
    public var lowPowerS0IdleCapable: Bool { bit(21) }

    /// Persistent CPU caches support, bits 23:22 (ACPI 6.5): 0 not
    /// reported, 1 not persistent, 2 persistent.
    public var persistentCpuCaches: UInt8 {
        UInt8(truncatingIfNeeded: (rawValue >> 22) & 3)
    }
}

/// IA-PC boot architecture flags (ACPI 6.5 Table 5.11).
public struct IapcBootArch: Equatable, Sendable {
    public var rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    /// `LEGACY_DEVICES`: there are user-visible ISA/LPC devices.
    public var legacyDevices: Bool { rawValue & 1 != 0 }

    /// 8042: there is a PS/2 keyboard controller.
    public var has8042: Bool { rawValue & 2 != 0 }

    /// VGA Not Present: do not probe VGA hardware.
    public var vgaNotPresent: Bool { rawValue & 4 != 0 }

    /// MSI Not Supported: do not enable message signaled interrupts.
    public var msiNotSupported: Bool { rawValue & 8 != 0 }

    /// `PCIe` ASPM Controls: the OS must not enable ASPM.
    public var pcieAspmControls: Bool { rawValue & 0x10 != 0 }

    /// CMOS RTC Not Present.
    public var cmosRtcNotPresent: Bool { rawValue & 0x20 != 0 }
}

/// Arm boot architecture flags (ACPI 6.5 Table 5.12).
public struct ArmBootArch: Equatable, Sendable {
    public var rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    /// `PSCI_COMPLIANT`: PSCI is implemented.
    public var psciCompliant: Bool { rawValue & 1 != 0 }

    /// `PSCI_USE_HVC`: call PSCI with HVC instead of SMC.
    public var psciUseHvc: Bool { rawValue & 2 != 0 }
}

extension Fadt: Equatable {
    public static func == (a: borrowing Fadt, b: borrowing Fadt) -> Bool {
        a.bytes.contentEquals(b.bytes)
    }
}
