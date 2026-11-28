// SPDX-License-Identifier: BSD-2-Clause
// Cuts the Rust workspace into a DAG of bounded slices (docs/PORTING_SPEC.md §2).
//
// A slice is a set of files, or a line range of one large file, from ONE crate,
// at most `cap` lines, that one worker ports in one pass. Edges:
// - crate edges: every slice of a crate needs every crate it depends on fully ported;
// - unit edges: inside a crate, a slice needs the slices holding the crate-level
//   modules its files name (`crate::x`); modules in one reference cycle are packed
//   in order and chained.

import Foundation

/// Where a crate goes (ADR-0006) and what it may use (ADR-0004).
public struct Target: Codable, Hashable, Sendable {
    public var package: String
    public var module: String
    public var tier: String
    /// L0 leaf types and formats, L1 subsystems and drivers, L2 orchestration.
    public var layer: Int
    /// Why no worker may start this crate yet (a convention not set by an exemplar or ADR).
    public var blockedBy: String?
}

public struct Slice: Codable, Hashable, Sendable {
    public var id: String
    public var crate: String
    public var target: Target
    public var files: [String]
    /// For a part of one large file: the 1-based, inclusive line range.
    public var range: [Int]?
    public var lines: Int
    public var tests: Int
    public var unsafeSites: Int
    /// Slices of the same crate this one needs.
    public var deps: [String]
    /// Crates (paths) that must be fully ported first.
    public var crates: [String]
    /// "port", or "generated" (run the ported generator; never port the file).
    public var kind: String
    /// Slices that forward-reference one another (one module, or one reference cycle, or one
    /// large file, split by the cap) form a chain, named by its first slice. A chain is ported
    /// as one unit, by one worker, and gated once at its end: no link builds alone.
    public var chain: String? = nil
    public var notes: [String]
}

public struct Plan: Codable, Sendable {
    public var baseline: String
    public var cap: Int
    public var crates: [String: Target]
    /// Rust #[test] count per crate, the floor for its Swift test count.
    public var crateTests: [String: Int]
    public var crateDeps: [String: [String]]
    public var forbidsUnsafe: [String]
    public var slices: [Slice]
}

/// UpperCamelCase from kebab or snake case: `acpi-tables` → `AcpiTables`.
func camel(_ s: String) -> String {
    s.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
}

/// The target of each crate. Module names are unique across the tree: drivers get a
/// `Driver` suffix, and a sys/* crate whose name a lib/* crate has gets `Subsystem`.
public func target(for crate: String, libNames: Set<String>) -> Target {
    let parts = crate.split(separator: "/").map(String.init)
    let leaf = parts.last ?? crate
    let cOrAsm = "the C/asm boundary exemplar (S2/S3, ADR-0003)"
    let kernelSplit = "the kernel module-split ADR (S3, ADR-0006)"
    switch parts.first {
    case "lib" where crate == "lib/regs":
        return Target(package: "abyss-kernel", module: "Mmio", tier: "kernel", layer: 1, blockedBy: cOrAsm)
    case "lib" where ["lib/pt", "lib/iommu", "lib/ktest"].contains(crate):
        return Target(package: "abyss-kernel", module: camel(leaf), tier: "lib", layer: 1,
                      blockedBy: crate == "lib/ktest" ? kernelSplit : nil)
    case "lib":
        let pkg: String = switch leaf {
        case "crc", "addr", "guid", "intmap", "radix", "logring", "idregs", "demangle", "crypto", "nicwatch":
            "abyss-support"
        case "acpi-tables", "aml", "acpi-platform", "acpi-corpus": "abyss-acpi"
        case "amdgpu", "nvgpu", "panthor", "kms-check", "drm-fourcc", "edid": "abyss-gpu"
        case "abi": "abyss-abi"
        default: "abyss-formats"
        }
        return Target(package: pkg, module: camel(leaf), tier: leaf == "abi" ? "lib + C headers" : "lib", layer: 0,
                      blockedBy: leaf == "abi" ? "the C-header layout exemplar (ADR-0003 §3)" : nil)
    case "kernel" where crate == "kernel/table":
        return Target(package: "abyss-abi", module: "SyscallTable", tier: "lib", layer: 0, blockedBy: nil)
    case "kernel":
        return Target(package: "abyss-kernel", module: "Kernel", tier: "kernel", layer: 2, blockedBy: kernelSplit)
    case "boot" where leaf == "bootproto":
        return Target(package: "abyss-boot", module: "BootProto", tier: "lib", layer: 0, blockedBy: nil)
    case "boot":
        return Target(package: "abyss-boot", module: leaf == "efi" ? "Efi" : "Loader", tier: "loader",
                      layer: leaf == "efi" ? 1 : 2, blockedBy: cOrAsm)
    case "arch":
        let name = parts.dropFirst().map { $0 == "x86_64" ? "Amd64" : $0 == "aarch64" ? "Arm64" : camel($0) }.joined()
        return Target(package: "abyss-kernel", module: leaf == "hal" ? "Hal" : "Arch" + name,
                      tier: "kernel + C/asm", layer: 1, blockedBy: cOrAsm)
    case "sys":
        let module = libNames.contains(leaf) ? camel(leaf) + "Subsystem" : camel(leaf)
        return Target(package: "abyss-kernel", module: module, tier: "lib + kernel", layer: 1, blockedBy: kernelSplit)
    case "drivers":
        return Target(package: "abyss-kernel", module: camel(leaf) + "Driver", tier: "lib + kernel", layer: 1,
                      blockedBy: kernelSplit)
    case "platform":
        return Target(package: "abyss-kernel", module: "Platform" + camel(leaf), tier: "lib + kernel", layer: 1,
                      blockedBy: kernelSplit)
    case "tools":
        // abyss-devtools' manifest is hand-written, which a parallel worker may not edit (spec §3).
        return Target(package: "abyss-devtools", module: camel(leaf), tier: "host", layer: 0,
                      blockedBy: "a hand port in the main session (abyss-devtools' manifest is hand-written)")
    default: // xtask
        return Target(package: "abyss-devtools", module: "abyss", tier: "host", layer: 2,
                      blockedBy: "ported subcommand by subcommand with the phase that needs each (ADR-0008)")
    }
}

/// Generated files and the generator crate whose port regenerates them.
let generators = [
    "lib/abi/src/syscall/generated.rs": "tools/syscallgen",
    "drivers/rge/src/generated.rs": "tools/rgegen",
]

/// Notes that put retrofit-hard work into the slices that must leave room for it
/// (docs/PORTING_SPEC.md §6).
func seamNotes(_ file: String) -> [String] {
    var out: [String] = []
    if file.hasSuffix("kernel/src/proc.rs") {
        out.append("seam: Process carries a personality (Abi.freeBsd64 now; .darwin64 later). Add the field and switch, zero cost on FreeBSD paths (ROADMAP Track M0).")
    }
    if file.contains("kernel/src/syscall/") && file.hasSuffix("mod.rs") {
        out.append("seam: syscall dispatch goes through one per-personality table lookup, so Darwin's BSD/Mach/machdep classes slot in (ROADMAP Track M0).")
    }
    if file.hasPrefix("sys/vm/src/map") {
        out.append("seam: a map entry records its mapping origin (native or a personality), for per-mapping syscall dispatch (ROADMAP Track M0).")
    }
    if file.hasPrefix("sys/vfs/src/namei") {
        out.append("seam: lookup takes an altroot prefix and a case-folding flag (ROADMAP Track M0).")
    }
    if file.hasSuffix("kernel/src/exec.rs") {
        out.append("seam: image activators are a list, so imgact_binmisc can hand Mach-O to darwinrun (ROADMAP Track M0).")
    }
    if file.hasSuffix("kernel/src/shared_page.rs") {
        out.append("seam: the shared page's layout allows a second, personality-specific page (the Darwin commpage).")
    }
    return out
}

/// The position of a slice in its crate (`sys/vm#3` → 3), for ordering slice ids.
func idOrder(_ id: String) -> Int { Int(id.split(separator: "#").last ?? "") ?? 0 }

/// Item boundaries for cutting a large file: a column-0 line that starts an item.
func itemStarts(_ text: String) -> [Int] {
    let starters = ["pub ", "pub(", "fn ", "impl", "struct ", "enum ", "const ", "static ", "mod ", "#[", "///", "unsafe ", "trait ", "type ", "macro_rules!"]
    var out: [Int] = []
    for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
    where starters.contains(where: { line.hasPrefix($0) }) {
        out.append(i + 1)
    }
    return out
}

/// Tarjan's strongly connected components over `nodes`, in reverse topological order
/// (a component comes after everything it depends on).
func components(_ nodes: [String], _ edges: [String: Set<String>]) -> [[String]] {
    var index = [String: Int](), low = [String: Int](), onStack = Set<String>(), stack: [String] = []
    var next = 0, out: [[String]] = []
    func visit(_ v: String) {
        index[v] = next; low[v] = next; next += 1
        stack.append(v); onStack.insert(v)
        for w in (edges[v] ?? []).sorted() {
            if index[w] == nil { visit(w); low[v] = min(low[v]!, low[w]!) }
            else if onStack.contains(w) { low[v] = min(low[v]!, index[w]!) }
        }
        if low[v] == index[v] {
            var c: [String] = []
            while let w = stack.popLast() { onStack.remove(w); c.append(w); if w == v { break } }
            out.append(c.sorted())
        }
    }
    for v in nodes where index[v] == nil { visit(v) }
    return out
}

/// Builds the plan. `text` returns a Rust file's contents (for cutting large files).
public func makePlan(crates: [RustCrate], baseline: String, cap: Int = 2000,
                     text: (String) -> String) throws -> Plan {
    let libNames = Set(crates.filter { $0.path.hasPrefix("lib/") }.map { String($0.path.dropFirst(4)) })
    var targets: [String: Target] = [:]
    for c in crates { targets[c.path] = target(for: c.path, libNames: libNames) }
    // Crate cycles would make the DAG unsatisfiable.
    let crateComps = components(crates.map(\.path), Dictionary(uniqueKeysWithValues: crates.map { ($0.path, Set($0.deps)) }))
    if let cyc = crateComps.first(where: { $0.count > 1 }) { throw PlanError.crateCycle(cyc) }

    var slices: [Slice] = []
    for c in crates {
        let t = targets[c.path]!
        let crateDeps = Set(c.deps)
        // Units and their edges; a name that is not a unit is defined at the crate root.
        let units = Set(c.files.map(\.unit))
        var edges: [String: Set<String>] = [:]
        for f in c.files where !f.generated {
            for u in f.uses { edges[f.unit, default: []].insert(units.contains(u) ? u : "") }
        }
        edges[""] = []  // the root's own items go first; its `mod` lines are not dependencies
        for u in units { edges[u]?.remove(u) }
        let order = components(units.sorted(), edges)

        var unitSlices: [String: [String]] = [:]
        var n = 0
        func emit(_ files: [RustFile], range: [Int]? = nil, lines: Int, kind: String = "port",
                  extraNotes: [String] = [], extraCrates: [String] = []) -> String {
            n += 1
            let id = c.path + "#" + String(n)
            var notes = files.flatMap { seamNotes($0.path) } + extraNotes
            if c.forbidsUnsafe { notes.append("forbid(unsafe_code) in Rust: unsafe ceiling 0 (ADR-0004)") }
            // A part of a large file counts only the tests and unsafe sites inside its range.
            var partTests = 0, partUnsafe = 0
            if let r = range, let f = files.first {
                let part = text(f.path).split(separator: "\n", omittingEmptySubsequences: false)
                    .dropFirst(r[0] - 1).prefix(r[1] - r[0] + 1).joined(separator: "\n")
                partTests = Scan.count(part, "#[test]")
                partUnsafe = Scan.count(part, "unsafe {") + Scan.count(part, "unsafe fn") + Scan.count(part, "unsafe impl")
            }
            slices.append(Slice(
                id: id, crate: c.path, target: t, files: files.map(\.path), range: range, lines: lines,
                tests: range == nil ? files.reduce(0) { $0 + $1.tests } : partTests,
                unsafeSites: range == nil ? files.reduce(0) { $0 + $1.unsafeSites } : partUnsafe,
                deps: [], crates: (crateDeps.union(extraCrates)).sorted(), kind: kind, notes: notes))
            return id
        }
        // Pack files in dependency order (components, then code before tests inside each),
        // carrying a batch across components, so a small crate root shares a slice with
        // what follows it instead of becoming a tiny slice everything waits on.
        var batch: [RustFile] = [], batchLines = 0
        var compSlices: [[String]] = Array(repeating: [], count: order.count)
        var compOf: [String: Int] = [:]
        for (i, comp) in order.enumerated() { for u in comp { compOf[u] = i } }
        func note(_ id: String, _ files: [RustFile]) {
            for f in files {
                unitSlices[f.unit, default: []].append(id)
                if let i = compOf[f.unit], compSlices[i].last != id { compSlices[i].append(id) }
            }
            for u in Set(files.map(\.unit)) { unitSlices[u] = Array(NSOrderedSet(array: unitSlices[u]!).array as! [String]) }
        }
        func flush() {
            if !batch.isEmpty { let id = emit(batch, lines: batchLines); note(id, batch); batch = []; batchLines = 0 }
        }
        for comp in order {
            let files = c.files.filter { comp.contains($0.unit) && !$0.generated }
                .sorted { ($0.path.contains("test") ? 1 : 0, $0.path) < ($1.path.contains("test") ? 1 : 0, $1.path) }
            for f in files {
                if f.lines > cap {
                    flush()
                    // Cut at item boundaries near every `cap * 3/4` lines; the parts chain.
                    let starts = itemStarts(text(f.path))
                    var from = 1
                    while from <= f.lines {
                        var to = f.lines
                        if f.lines - from + 1 > cap {
                            let want = from + cap * 3 / 4
                            to = (starts.last(where: { $0 <= want && $0 > from + cap / 4 }) ?? want) - 1
                        }
                        let id = emit([f], range: [from, to], lines: to - from + 1,
                                      extraNotes: ["part of a large file: port lines \(from)–\(to) only; earlier parts are already in the module"])
                        note(id, [f])
                        from = to + 1
                    }
                } else {
                    if batchLines + f.lines > cap { flush() }
                    batch.append(f); batchLines += f.lines
                }
            }
        }
        flush()
        // A component (a module, or modules in one reference cycle) spread over several
        // slices is ported in order: each of its slices needs the one before.
        for ids in compSlices {
            for (i, id) in ids.enumerated() where i > 0 {
                if let k = slices.firstIndex(where: { $0.id == id }) { slices[k].deps.append(ids[i - 1]) }
            }
        }
        // Its files may refer forward to one another, so the slices of such a component form a
        // chain; chains that share a slice merge (union-find over slice ids).
        var parent: [String: String] = [:]
        func find(_ x: String) -> String { var x = x; while let p = parent[x], p != x { x = p }; return x }
        for ids in compSlices where ids.count > 1 {
            for id in ids { if parent[id] == nil { parent[id] = id } }
            for id in ids.dropFirst() {
                let (a, b) = (find(ids[0]), find(id))
                if a != b {
                    // The chain is named by its earliest slice.
                    let (lo, hi) = idOrder(a) < idOrder(b) ? (a, b) : (b, a)
                    parent[hi] = lo
                }
            }
        }
        for k in slices.indices where slices[k].crate == c.path {
            if parent[slices[k].id] != nil { slices[k].chain = find(slices[k].id) }
        }
        // Unit edges become slice edges: a slice needs the last slice of each unit it uses.
        for k in slices.indices where slices[k].crate == c.path {
            let myUnits = Set(c.files.filter { slices[k].files.contains($0.path) }.map(\.unit))
            var need = Set(slices[k].deps)
            for u in myUnits { for d in edges[u] ?? [] where !myUnits.contains(d) { if let last = unitSlices[d]?.last { need.insert(last) } } }
            if !myUnits.contains(""), let root = unitSlices[""]?.last { need.insert(root) }
            need.remove(slices[k].id)
            slices[k].deps = need.sorted()
        }
        // Generated files: regenerate with the ported generator.
        for f in c.files where f.generated {
            let gen = generators[f.path]
            _ = emit([f], lines: 0, kind: "generated",
                     extraNotes: ["generated: do not port. Run the ported generator \(gen ?? "(unknown: find it in the Rust tree's build/ or tools/)") and check its output in."],
                     extraCrates: gen.map { [$0] } ?? [])
        }
    }
    var tests: [String: Int] = [:]
    for c in crates { tests[c.path] = c.tests }
    var crateDeps = Dictionary(uniqueKeysWithValues: crates.map { ($0.path, $0.deps) })

    // New work that is harder to retrofit than to do first (docs/PORTING_SPEC.md §6).
    // It joins the DAG as a pseudo-crate: what needs it waits for it.
    for (i, n) in newWork.enumerated() {
        targets[n.id] = n.target
        tests[n.id] = 0
        crateDeps[n.id] = []
        slices.insert(Slice(id: n.id + "#1", crate: n.id, target: n.target, files: [], range: nil, lines: 0, tests: 0,
                            unsafeSites: 0, deps: [], crates: [], kind: "new", notes: n.notes), at: i)
        for k in slices.indices where slices[k].crate != n.id && n.neededBy(slices[k], slices[k].files.map(text).joined(separator: "\n")) {
            slices[k].crates = Array(Set(slices[k].crates + [n.id])).sorted()
            crateDeps[slices[k].crate] = Array(Set((crateDeps[slices[k].crate] ?? []) + [n.id])).sorted()
        }
    }
    return Plan(baseline: baseline, cap: cap, crates: targets, crateTests: tests, crateDeps: crateDeps,
                forbidsUnsafe: crates.filter(\.forbidsUnsafe).map(\.path).sorted(), slices: slices)
}

/// A new module with no Rust counterpart that the port needs before the slices it names.
struct NewWork: Sendable {
    var id: String
    var target: Target
    var notes: [String]
    /// Whether a slice needs it, given the slice and its Rust text.
    var neededBy: @Sendable (Slice, String) -> Bool
}

/// Retrofit-hard new work. Everything else new (the personality, the installer, the
/// distribution) comes after the port (ADR-0005, docs/PORTING_SPEC.md §6).
let newWork: [NewWork] = [
    NewWork(
        id: "new/fmt",
        target: Target(package: "abyss-support", module: "Fmt", tier: "lib", layer: 0, blockedBy: nil),
        notes: [
            "new: the replacement for core::fmt in Embedded code (ADR-0004): a TextOutput protocol (write(utf8: Span<UInt8>), write(_: StaticString)), integer formatting (decimal, hex with width and 0x), and the `report(_:to:)` convention for Display impls. Host forms stay CustomStringConvertible under #if !hasFeature(Embedded).",
            "Every Embedded slice that formats text waits for this one; 287 format!/write! sites in lib/, 32 Display impls and 278 kprintln! sites in the baseline use it.",
        ],
        neededBy: { s, _ in embeddedBuilt(s.target.tier) && !["lib/crc", "lib/addr"].contains(s.crate) }),
    NewWork(
        id: "new/collections",
        target: Target(package: "abyss-support", module: "Collections", tier: "lib", layer: 0, blockedBy: nil),
        notes: [
            "new: ARC-free collections for Embedded code, over UniqueArray (ARC-free in Embedded 6.4.0 with the driver's flags): OrderedMap and OrderedSet (for BTreeMap/BTreeSet: sorted iteration, range queries, first/last, entry-style update) and Deque (for VecDeque: a ring buffer). ~Copyable-friendly, fallible growth (throws on allocation failure, as Rust's try_reserve), no Dictionary/Set (ARC).",
            "Measure before choosing the structure: the baseline has 382 BTreeMap, 69 BTreeSet and 132 VecDeque uses; a sorted UniqueArray is the simple first version if the hot users' sizes allow it (check sys/vm, sys/vfs, lib/aml), with the same API so a B-tree can replace it.",
        ],
        neededBy: { s, text in
            embeddedBuilt(s.target.tier) && (text.contains("BTreeMap") || text.contains("BTreeSet") || text.contains("VecDeque"))
        }),
    // Before new/alloc: each entry's predicate sees only the slices already inserted, and
    // new/shared needs new/alloc.
    NewWork(
        id: "new/shared",
        target: Target(package: "abyss-support", module: "Shared", tier: "lib", layer: 0, blockedBy: nil),
        notes: [
            "new: Rust's Arc<[T]> for immutable plain data (ADR-0009, docs/design/SHARED.md): SharedArray<Element: BitwiseCopyable> and SharedBytes, one allocation with an atomic intrusive count, a ~Copyable handle with clone(), deinit as Arc::drop. Unsafe budget 20; clients write none.",
            "General Arc<T> (Weak, dyn, interior mutability) stays with the kernel split (PORTING_SPEC §6).",
        ],
        neededBy: { s, text in embeddedBuilt(s.target.tier) && text.contains("Arc<[") }),
    NewWork(
        id: "new/alloc",
        target: Target(package: "abyss-support", module: "Alloc", tier: "lib", layer: 0, blockedBy: nil),
        notes: [
            "new: fallible allocation (ADR-0009, docs/design/ALLOC.md): AllocError, Heap.allocate (posix_memalign or nil; host-only failure injection), TryArray<Element: ~Copyable> with reserve/reserveExact throws(AllocError); re-base Collections' Deque on it and add Deque.reserve. Unsafe budget 30; Collections stays at zero.",
            "6.4.0's UniqueArray cannot fail, and Embedded's weak swift_slowAlloc dereferences null when posix_memalign fails (tools/probes/alloc-failure/). 44 try_reserve sites in the baseline.",
        ],
        neededBy: { s, text in
            embeddedBuilt(s.target.tier) && (text.contains("try_reserve") || ["new/shared", "new/collections"].contains(s.crate))
        }),
]
