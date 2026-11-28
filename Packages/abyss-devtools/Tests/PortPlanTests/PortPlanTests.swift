// SPDX-License-Identifier: BSD-2-Clause
import Testing
@testable import PortPlan

@Test func cargoScanning() {
    let ws = """
        [workspace]
        members = [
            "lib/crc",   # a comment
            "sys/vm",
        ]
        """
    #expect(Scan.members(ws) == ["lib/crc", "sys/vm"])
    let member = """
        [package]
        name = "vm"
        path = "src/lib.rs"
        [dependencies]
        addr = { path = "../../lib/addr" }
        kaio = { path = "../sys/aio", package = "aio" }
        [target.'cfg(target_arch = "x86_64")'.dependencies]
        arch = { path = "../arch/x86_64" }
        """
    #expect(Scan.pathDeps(member) == ["../../lib/addr", "../sys/aio", "../arch/x86_64"])
}

@Test func moduleReferences() {
    let src = """
        use crate::{map::Entry, object, phys::{self, Frame}};
        use crate::slab::Slab;
        fn f() { crate::dma::sync(); }
        """
    #expect(Scan.crateRefs(src) == ["map", "object", "phys", "slab", "dma"])
    #expect(Scan.unit(ofSourcePath: "lib.rs") == "")
    #expect(Scan.unit(ofSourcePath: "map.rs") == "map")
    #expect(Scan.unit(ofSourcePath: "map/tests.rs") == "map")
}

@Test func componentsAreDependencyOrdered() {
    // a -> b -> c, and d <-> e form one component.
    let comps = components(["a", "b", "c", "d", "e"], ["a": ["b"], "b": ["c"], "d": ["e"], "e": ["d"]])
    #expect(comps.firstIndex(of: ["c"])! < comps.firstIndex(of: ["b"])!)
    #expect(comps.firstIndex(of: ["b"])! < comps.firstIndex(of: ["a"])!)
    #expect(comps.contains(["d", "e"]))
}

@Test func slicingRespectsCapAndEdges() throws {
    func file(_ p: String, _ lines: Int, unit: String, uses: [String] = [], tests: Int = 0) -> RustFile {
        RustFile(path: "sys/x/src/" + p, lines: lines, tests: tests, unsafeSites: 0, unit: unit, uses: uses, generated: false)
    }
    let crates = [
        RustCrate(path: "lib/a", deps: [], files: [file("lib.rs", 100, unit: "")], forbidsUnsafe: true),
        RustCrate(path: "sys/x", deps: ["lib/a"], files: [
            file("lib.rs", 300, unit: ""),
            file("map.rs", 1500, unit: "map", uses: ["phys"], tests: 3),
            file("phys.rs", 900, unit: "phys"),
        ], forbidsUnsafe: false),
    ]
    let plan = try makePlan(crates: crates, baseline: "test", cap: 2000) { _ in "" }
    let x = plan.slices.filter { $0.crate == "sys/x" }
    #expect(x.allSatisfy { $0.lines <= 2000 })
    #expect(x.allSatisfy { $0.crates.contains("lib/a") && $0.crates.contains("new/fmt") })
    #expect(plan.slices.first?.id == "new/fmt#1")
    let mapSlice = try #require(x.first { $0.files.contains("sys/x/src/map.rs") })
    let physSlice = try #require(x.first { $0.files.contains("sys/x/src/phys.rs") })
    #expect(mapSlice.deps.contains(physSlice.id) || mapSlice.id == physSlice.id)
    #expect(plan.slices.first { $0.crate == "lib/a" }!.notes.contains { $0.contains("unsafe ceiling 0") })
    #expect(plan.crates["sys/x"]!.module == "X")
}

@Test func moduleNamesAreUnique() {
    let libs: Set = ["hid", "usb"]
    #expect(target(for: "sys/hid", libNames: libs).module == "HidSubsystem")
    #expect(target(for: "lib/hid", libNames: libs).module == "Hid")
    #expect(target(for: "drivers/hda", libNames: libs).module == "HdaDriver")
    #expect(target(for: "arch/x86_64/mem", libNames: libs).module == "ArchAmd64Mem")
    #expect(target(for: "lib/acpi-tables", libNames: libs).module == "AcpiTables")
}

@Test func manifestForPresentModules() {
    let mods = [
        PresentModule(name: "Crc", package: "abyss-support", tier: "lib", deps: [], hasTests: true,
                      hasResources: false, hasTestFixtures: false),
        PresentModule(name: "Gpt", package: "abyss-formats", tier: "lib", deps: ["Crc"], hasTests: true,
                      hasResources: false, hasTestFixtures: true),
    ]
    let m = manifest(package: "abyss-formats", modules: mods)
    #expect(m.contains(".package(path: \"../abyss-support\")"))
    #expect(m.contains(".product(name: \"Crc\", package: \"abyss-support\")"))
    #expect(m.contains("resources: [.copy(\"Fixtures\")]"))
    #expect(packageOrder(mods).firstIndex(of: "abyss-support")! < packageOrder(mods).firstIndex(of: "abyss-formats")!)
}
