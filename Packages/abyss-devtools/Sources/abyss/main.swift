// SPDX-License-Identifier: BSD-2-Clause
// abyss: the AbyssBSD build driver (ADR-0008).
//
//   abyss tablegen [--check]      write (or verify) the generated tables
//   abyss embedded [module...]    compile [lib] modules as Embedded Swift for every arch
//   abyss check-arc <image.elf>   fail if a linked image uses the Swift refcounting runtime
//   abyss selftest                prove the checks catch what they claim to (controls)
//
// SwiftPM builds and tests the packages on the host (tools/dev). This driver
// owns what SwiftPM cannot express: Embedded whole-module builds per arch,
// assembly and C, linker scripts, images, and the checks on linked objects.
// It replaces cargo xtask; it calls swiftc, clang and ld.lld directly, so the
// stack gains no CMake and no Python.

import Foundation
import PortPlan
import TableGen

// MARK: - Environment

struct Failure: Error, CustomStringConvertible { let description: String }

/// The repository root: the nearest directory above the working directory with `.swift-version`.
func repoRoot() throws -> URL {
    var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    while dir.path != "/" {
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".swift-version").path) {
            return dir
        }
        dir.deleteLastPathComponent()
    }
    throw Failure(description: "not inside the AbyssBSD tree (no .swift-version above here)")
}

/// The pinned toolchain's bin directory: $ABYSS_TOOLCHAIN, or swiftly's location for `.swift-version`.
func toolchainBin(root: URL) throws -> URL {
    if let env = ProcessInfo.processInfo.environment["ABYSS_TOOLCHAIN"] {
        return URL(fileURLWithPath: env).appendingPathComponent("usr/bin")
    }
    let r = try run("/usr/bin/env", ["swiftly", "use", "--print-location"], cwd: root, quiet: true)
    let path = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
    guard r.status == 0, !path.isEmpty else {
        throw Failure(description: "swiftly could not locate the pinned toolchain; set ABYSS_TOOLCHAIN")
    }
    return URL(fileURLWithPath: path).appendingPathComponent("usr/bin")
}

@discardableResult
func run(_ exe: String, _ args: [String], cwd: URL? = nil, quiet: Bool = false) throws
    -> (status: Int32, output: String)
{
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    if let cwd { p.currentDirectoryURL = cwd }
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let out = String(decoding: data, as: UTF8.self)
    // Show warnings on success too: -Wwarning PerformanceHints is only useful if seen.
    if !quiet, !data.isEmpty { FileHandle.standardError.write(data) }
    return (p.terminationStatus, out)
}

// MARK: - Targets and tiers (ADR-0002, ADR-0004)

struct Arch {
    let name: String
    let triple: String
    /// Clang flags, passed to Swift's C importer too: no red zone, no FP/SIMD in the kernel.
    let cflags: [String]
}

let arches = [
    // Swift's shims need `long double`, so amd64 can drop only SSE and MMX:
    // floating point in kernel Swift would silently become x87. Don't use it.
    Arch(name: "amd64", triple: "x86_64-unknown-none-elf", cflags: ["-mno-red-zone", "-mno-sse", "-mno-mmx"]),
    Arch(name: "arm64", triple: "aarch64-none-none-elf", cflags: ["-mgeneral-regs-only"]),
]

/// Flags every Embedded module is held to (ADR-0002). Images are always -Osize:
/// static initialisation of globals depends on the optimiser.
func embeddedFlags(_ arch: Arch) -> [String] {
    var f = [
        "-target", arch.triple,
        "-enable-experimental-feature", "Embedded",
        "-enable-experimental-feature", "Lifetimes",
        "-parse-as-library", "-wmo", "-Osize",
        "-strict-memory-safety", "-Werror", "StrictMemorySafety",
        "-Werror", "EmbeddedRestrictions", "-Wwarning", "PerformanceHints",
        "-enforce-exclusivity=unchecked",
        "-Xfrontend", "-function-sections",
        "-Xcc", "-std=c23", "-Xcc", "-fPIE", "-Xcc", "-ffunction-sections", "-Xcc", "-fdata-sections",
    ]
    for c in arch.cflags { f += ["-Xcc", c] }
    return f
}

/// The Embedded modules present on disk, from docs/port/plan.json (ADR-0006: nothing
/// to register by hand). Pure kernel and loader modules join once their tier has an
/// exemplar; for now every Embedded module is Swift-only.
func embeddedModules(root: URL) throws -> [PresentModule] {
    presentModules(plan: try loadPlan(root: root), repo: root).filter { embeddedBuilt($0.tier) }
}

/// Undefined symbols a [lib] object may leave for the image to supply:
/// lib/rt's C runtime and the kernel allocator (ADR-0003). `arc4random_buf` seeds
/// Swift's `Hasher` (any `Hashable`): the kernel supplies it from sys/random, as
/// FreeBSD's arc4random_buf(9); the loader supplies a fixed seed, as nothing it
/// hashes is attacker-chosen.
let runtimeSymbols: Set<String> = [
    "memset", "memcpy", "memmove", "memcmp", "__stack_chk_fail", "__stack_chk_guard",
    "posix_memalign", "free", "__udivti3", "__umodti3", "__divti3", "__modti3",
    "arc4random_buf",
]

// MARK: - Commands

func tablegen(root: URL, check: Bool) throws {
    var stale: [String] = []
    for (path, text) in generatedFiles() {
        let url = root.appendingPathComponent(path)
        let current = try? String(contentsOf: url, encoding: .utf8)
        if current == text { continue }
        if check { stale.append(path); continue }
        try text.write(to: url, atomically: true, encoding: .utf8)
        note("wrote \(path)")
    }
    if !stale.isEmpty {
        throw Failure(description: "generated files are stale (run `abyss tablegen`): " + stale.joined(separator: ", "))
    }
    if check { note("tablegen: up to date") }
}

func embedded(root: URL, names: [String]) throws {
    let bin = try toolchainBin(root: root)
    let modules = try embeddedModules(root: root)
    let wanted = names.isEmpty ? modules : try names.map { n in
        guard let m = modules.first(where: { $0.name == n }) else {
            throw Failure(description: "no Embedded module \(n) on disk")
        }
        return m
    }
    let nm = bin.appendingPathComponent("llvm-nm").path
    for arch in arches {
        let out = root.appendingPathComponent(".build/embedded/\(arch.name)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        // Dependencies first, so each module's imports exist for this arch. A module may
        // leave references to what its dependencies define.
        var built = Set<String>()
        var defines: [String: Set<String>] = [:]
        func build(_ m: PresentModule) throws {
            if built.contains(m.name) { return }
            var provided = runtimeSymbols
            for d in m.deps {
                guard let dm = modules.first(where: { $0.name == d }) else {
                    throw Failure(description: "\(m.name) depends on \(d), which has no Embedded build")
                }
                try build(dm)
                provided.formUnion(defines[d] ?? [])
            }
            let src = root.appendingPathComponent("Packages/\(m.package)/Sources/\(m.name)")
            let files = try FileManager.default.subpathsOfDirectory(atPath: src.path)
                .filter { $0.hasSuffix(".swift") }.sorted().map { src.appendingPathComponent($0).path }
            let obj = out.appendingPathComponent("\(m.name).o").path
            let args = embeddedFlags(arch) + [
                "-module-name", m.name, "-I", out.path,
                "-emit-module", "-emit-module-path", out.appendingPathComponent("\(m.name).swiftmodule").path,
                "-c", "-o", obj,
            ] + files
            guard try run(bin.appendingPathComponent("swiftc").path, args).status == 0 else {
                throw Failure(description: "\(m.name): Embedded build failed for \(arch.name)")
            }
            let undefined = try run(nm, ["--undefined-only", "--format=just-symbols", obj], quiet: true)
                .output.split(separator: "\n").map(String.init)
            let extra = undefined.filter { !provided.contains($0) }
            guard extra.isEmpty else {
                throw Failure(description: "\(m.name) (\(arch.name)) needs symbols no image supplies: "
                    + extra.joined(separator: " "))
            }
            let (roots, arc) = try moduleArc(module: m.name, object: obj, bin: bin)
            guard arc.isEmpty else {
                throw Failure(description: "\(m.name) (\(arch.name)) uses the refcounting runtime: "
                    + arc.joined(separator: " ") + " (Array, String, a class or a capturing closure?)")
            }
            var mine = Set(try run(nm, ["--defined-only", "--extern-only", "--format=just-symbols", obj], quiet: true)
                .output.split(separator: "\n").map(String.init))
            for d in m.deps { mine.formUnion(defines[d] ?? []) }
            defines[m.name] = mine
            try checkClients(of: m, arch: arch, out: out, bin: bin, root: root, provided: provided.union(mine),
                             objects: [obj] + allDeps(m, modules).map { out.appendingPathComponent("\($0).o").path })
            built.insert(m.name)
            note("embedded \(arch.name) \(m.name): ok (\(roots) roots, no ARC)")
        }
        for m in wanted { try build(m) }
    }
}

/// The Swift refcounting entry points. After --gc-sections they survive only if used.
let arcSymbols = [
    "swift_allocObject", "swift_allocBox", "swift_allocEmptyBox", "swift_retain", "swift_retain_n",
    "swift_release", "swift_release_n", "swift_bridgeObjectRetain", "swift_bridgeObjectRelease",
    "swift_deallocObject", "swift_deallocClassInstance",
]

/// The ARC symbols a linked image defines. On 6.4, Embedded treats bit-63 pointers as
/// immortal, so in the higher-half kernel retain and release do nothing and objects leak.
func arcUses(image: String, bin: URL) throws -> [String] {
    let r = try run(bin.appendingPathComponent("llvm-nm").path,
                    ["--defined-only", "--format=just-symbols", image], quiet: true)
    guard r.status == 0 else { throw Failure(description: "llvm-nm failed on \(image)") }
    let defined = Set(r.output.split(separator: "\n").map(String.init))
    return arcSymbols.filter(defined.contains)
        + defined.filter { $0.hasPrefix("swift_isUniquelyReferenced") }.sorted()
}

/// [lib] code is ARC-free (ADR-0004), but EmbeddedRestrictions allows Array and String.
/// So link a module's object alone, rooted at its own symbols, and return the
/// refcounting entry points that survive --gc-sections. `@inlinable` bodies are not in
/// the object: their ARC shows only when an image that uses them is checked.
func moduleArc(module: String, object: String, bin: URL) throws -> (roots: Int, arc: [String]) {
    let roots = try run(bin.appendingPathComponent("llvm-nm").path,
                        ["--defined-only", "--extern-only", "--format=just-symbols", object], quiet: true)
        .output.split(separator: "\n").map(String.init).filter { $0.hasPrefix("$e\(module.count)\(module)") }
    let elf = object + ".roots.elf"
    guard try run(bin.appendingPathComponent("ld.lld").path, [
        "--gc-sections", "--unresolved-symbols=ignore-all", "-static", "-e", "0", "-o", elf, object,
    ] + roots.flatMap { ["-u", $0] }).status == 0 else {
        throw Failure(description: "\(module): root link of \(object) failed")
    }
    return (roots.count, try arcUses(image: elf, bin: bin))
}

func checkArc(root: URL, image: String) throws {
    let found = try arcUses(image: image, bin: try toolchainBin(root: root))
    guard found.isEmpty else {
        throw Failure(description: """
            \(image) uses the Swift refcounting runtime: \(found.joined(separator: " "))
            Classes, capturing closures, existentials and copy-on-write collections leak in the
            kernel. Use ~Copyable types, UniqueBox/UniqueArray and intrusive counts. Find the user
            with: ld.lld --why-live=<symbol> ...
            """)
    }
    note("check-arc: \(image): no refcounting")
}

/// Links two tiny images, one that allocates a class and one that does not, and
/// checks that check-arc rejects the first and accepts the second.
func selftest(root: URL) throws {
    let bin = try toolchainBin(root: root)
    let dir = root.appendingPathComponent(".build/selftest")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let controls = [
        // The object must escape: a local one is promoted to the stack and needs no ARC.
        ("positive", """
            final class Box { var v: UInt64 = 0 }
            nonisolated(unsafe) var kept: Box? = nil
            @c func entry() -> UInt64 { let b = Box(); b.v = 7; kept = b; return b.v }

            """, true),
        ("negative", "struct Box: ~Copyable { var v: UInt64 = 0 }\n@c func entry() -> UInt64 { var b = Box(); b.v = 7; return b.v }\n", false),
    ]
    for arch in arches {
        for (name, source, expectArc) in controls {
            let src = dir.appendingPathComponent("\(name).swift")
            try source.write(to: src, atomically: true, encoding: .utf8)
            let obj = dir.appendingPathComponent("\(name)-\(arch.name).o").path
            let elf = dir.appendingPathComponent("\(name)-\(arch.name).elf").path
            // The positive control uses a class on purpose, which EmbeddedRestrictions
            // would refuse; drop that one -Werror group for the controls.
            var args = embeddedFlags(arch)
            if let i = args.firstIndex(of: "EmbeddedRestrictions") { args.removeSubrange((i - 1)...i) }
            guard try run(bin.appendingPathComponent("swiftc").path, args + ["-c", "-o", obj, src.path]).status == 0 else {
                throw Failure(description: "selftest: control \(name) did not compile for \(arch.name)")
            }
            guard try run(bin.appendingPathComponent("ld.lld").path, [
                "--gc-sections", "-e", "entry", "--unresolved-symbols=ignore-all", "-static", "-o", elf, obj,
            ]).status == 0 else {
                throw Failure(description: "selftest: control \(name) did not link for \(arch.name)")
            }
            let found = try arcUses(image: elf, bin: bin)
            guard found.isEmpty != expectArc else {
                throw Failure(description: "selftest: check-arc got the \(name) control wrong on \(arch.name) (found: \(found))")
            }
            note("selftest \(arch.name) check-arc \(name) control: ok")
        }
        // The [lib] module check: a public function returning an Array must be caught.
        let libControls = [
            ("LeakControl", "public func leak(_ n: UInt8) -> [UInt8] { [1, 2, n] }\n", true),
            ("CleanControl", "public func sum(_ a: UInt8, _ b: UInt8) -> UInt16 { UInt16(a) + UInt16(b) }\n", false),
        ]
        for (name, source, expectArc) in libControls {
            let src = dir.appendingPathComponent("\(name).swift")
            try source.write(to: src, atomically: true, encoding: .utf8)
            let obj = dir.appendingPathComponent("\(name)-\(arch.name).o").path
            guard try run(bin.appendingPathComponent("swiftc").path,
                          embeddedFlags(arch) + ["-module-name", name, "-c", "-o", obj, src.path]).status == 0 else {
                throw Failure(description: "selftest: control \(name) did not compile for \(arch.name)")
            }
            let (_, arc) = try moduleArc(module: name, object: obj, bin: bin)
            guard arc.isEmpty != expectArc else {
                throw Failure(description: "selftest: the module ARC check got \(name) wrong on \(arch.name) (found: \(arc))")
            }
            note("selftest \(arch.name) module-arc \(name): ok")
        }
    }
}

// MARK: - Main

let usage = """
    usage: abyss tablegen [--check]
           abyss plan [--check] | packages [--check] | ledger [--check] | order
           abyss ready [--layer N] [--limit N] [--only id,id]
           abyss slice-check <id> --base <ref> [--integration]
           abyss embedded [module...]
           abyss check-arc <image.elf>
           abyss selftest
    """

do {
    let args = Array(CommandLine.arguments.dropFirst())
    let root = try repoRoot()
    switch args.first {
    case "tablegen": try tablegen(root: root, check: args.dropFirst().contains("--check"))
    case "embedded": try embedded(root: root, names: Array(args.dropFirst()))
    case "check-arc" where args.count == 2: try checkArc(root: root, image: args[1])
    case "selftest": try selftest(root: root)
    case "plan": try planCommand(root: root, check: args.contains("--check"))
    case "packages": try packagesCommand(root: root, check: args.contains("--check"))
    case "ledger": try ledgerCommand(root: root, check: args.contains("--check"))
    case "order": try orderCommand(root: root)
    case "ready":
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        try readyCommand(root: root, layer: value("--layer").flatMap(Int.init), limit: value("--limit").flatMap(Int.init),
                         only: value("--only").map { Set($0.split(separator: ",").map(String.init)) })
    case "slice-check" where args.count >= 2:
        guard let i = args.firstIndex(of: "--base"), i + 1 < args.count else {
            throw Failure(description: "slice-check needs --base <ref> (the integration branch)")
        }
        try sliceCheck(root: root, id: args[1], base: args[i + 1], integration: args.contains("--integration"))
    default:
        FileHandle.standardError.write(Data((usage + "\n").utf8))
        exit(2)
    }
} catch {
    FileHandle.standardError.write(Data("abyss: \(error)\n".utf8))
    exit(1)
}
