// SPDX-License-Identifier: BSD-2-Clause
// Reads the frozen AbyssBSD-Rust workspace: its members, their path
// dependencies, their source files, and the intra-crate module references
// that order slices inside a crate (docs/PORTING_SPEC.md §2).

import Foundation

/// One Rust source file.
public struct RustFile: Codable, Hashable, Sendable {
    /// Path relative to the Rust workspace root.
    public var path: String
    public var lines: Int
    public var tests: Int
    public var unsafeSites: Int
    /// The crate-level module this file belongs to: `""` for the crate root
    /// (lib.rs, main.rs), `vm` for src/vm.rs and everything under src/vm/.
    public var unit: String
    /// The crate-level modules this file names through `crate::` (and `super::`
    /// from a top-level file, which is the crate root).
    public var uses: [String]
    /// A generated file: port its generator, never the file (ADR-0007).
    public var generated: Bool
}

/// One workspace member.
public struct RustCrate: Codable, Hashable, Sendable {
    /// Member path, the crate's identity (`sys/vm`).
    public var path: String
    /// Workspace members this crate depends on, by path (any dependency section).
    public var deps: [String]
    public var files: [RustFile]
    public var forbidsUnsafe: Bool
    public var lines: Int { files.reduce(0) { $0 + $1.lines } }
    public var tests: Int { files.reduce(0) { $0 + $1.tests } }
}

public enum PlanError: Error, CustomStringConvertible {
    case unreadable(String)
    case unknownDependency(crate: String, path: String)
    case crateCycle([String])
    public var description: String {
        switch self {
        case .unreadable(let p): "cannot read \(p)"
        case .unknownDependency(let c, let p): "\(c) depends on \(p), which is not a workspace member"
        case .crateCycle(let c): "crate dependency cycle: \(c.joined(separator: " -> "))"
        }
    }
}

/// Text helpers over Rust and TOML source. Approximate by design: they feed ordering
/// and sizing, and a worker that finds a missed dependency reports it.
enum Scan {
    /// The `members = [ ... ]` list of a workspace Cargo.toml.
    static func members(_ toml: String) -> [String] {
        guard let start = toml.range(of: "members"), let open = toml[start.upperBound...].firstIndex(of: "["),
              let close = toml[open...].firstIndex(of: "]") else { return [] }
        return toml[toml.index(after: open)..<close].split(separator: "\n").compactMap { line in
            let t = line.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
            let q = t.split(separator: "\"", omittingEmptySubsequences: false)
            return q.count >= 3 ? String(q[1]) : nil
        }
    }

    /// Every `path = "..."` inside a dependency table entry of a member's Cargo.toml.
    static func pathDeps(_ toml: String) -> [String] {
        var out: [String] = []
        var inDeps = false
        for raw in toml.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inDeps = line.contains("dependencies"); continue }
            guard inDeps, let r = line.range(of: "path") else { continue }
            let rest = line[r.upperBound...]
            let q = rest.split(separator: "\"", omittingEmptySubsequences: false)
            if q.count >= 3, rest.trimmingCharacters(in: .whitespaces).hasPrefix("=") { out.append(String(q[1])) }
        }
        return out
    }

    static func count(_ text: String, _ needle: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    /// Crate-level module names a file refers to through `crate::`.
    static func crateRefs(_ text: String) -> Set<String> {
        var out = Set<String>()
        let ident = { (c: Character) in c.isLetter || c.isNumber || c == "_" }
        var rest = Substring(text)
        while let r = rest.range(of: "crate::") {
            rest = rest[r.upperBound...]
            if rest.first == "{" {
                // use crate::{a, b::c, d::{...}}: the top-level names of the group.
                var depth = 0, word = "", atTop = true
                for c in rest.dropFirst() {
                    if c == "{" { depth += 1 } else if c == "}" {
                        if depth == 0 { break }
                        depth -= 1
                    } else if depth == 0 {
                        if ident(c) { if atTop { word.append(c) } }
                        else if c.isWhitespace { if !word.isEmpty { out.insert(word); word = "" } }
                        else {
                            if !word.isEmpty { out.insert(word); word = "" }
                            atTop = (c == ",")
                        }
                    }
                }
                if !word.isEmpty { out.insert(word) }
            } else {
                let name = String(rest.prefix(while: ident))
                if !name.isEmpty { out.insert(name) }
            }
        }
        return out
    }

    /// The crate-level module of `rel` (a path under the crate's `src/`).
    static func unit(ofSourcePath rel: String) -> String {
        let parts = rel.split(separator: "/").map(String.init)
        guard let first = parts.first else { return "" }
        if parts.count == 1 {
            let stem = first.hasSuffix(".rs") ? String(first.dropLast(3)) : first
            return ["lib", "main"].contains(stem) ? "" : stem
        }
        return first
    }
}

/// Loads every member of the workspace at `root`.
public func loadWorkspace(root: URL) throws -> [RustCrate] {
    let fm = FileManager.default
    func read(_ url: URL) throws -> String {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { throw PlanError.unreadable(url.path) }
        return s
    }
    let members = Scan.members(try read(root.appendingPathComponent("Cargo.toml")))
    let memberSet = Set(members)
    var crates: [RustCrate] = []
    for m in members {
        let dir = root.appendingPathComponent(m)
        let toml = try read(dir.appendingPathComponent("Cargo.toml"))
        var deps: [String] = []
        for p in Scan.pathDeps(toml) {
            let resolved = URL(fileURLWithPath: p, relativeTo: dir).standardizedFileURL.path
            let rel = String(resolved.dropFirst(root.standardizedFileURL.path.count + 1))
            guard memberSet.contains(rel) else { throw PlanError.unknownDependency(crate: m, path: p) }
            if rel != m { deps.append(rel) }
        }
        // Source files under src/, excluding nested members (kernel/table, arch/*/mem).
        let nested = members.filter { $0.hasPrefix(m + "/") }.map { String($0.dropFirst(m.count + 1)) }
        let src = dir.appendingPathComponent("src")
        var files: [RustFile] = []
        var forbids = false
        let subpaths = (try? fm.subpathsOfDirectory(atPath: src.path)) ?? []
        for rel in subpaths.sorted() where rel.hasSuffix(".rs") {
            if nested.contains(where: { ("src/" + rel).hasPrefix($0 + "/") }) { continue }
            let text = try read(src.appendingPathComponent(rel))
            let unit = Scan.unit(ofSourcePath: rel)
            var uses = Scan.crateRefs(text)
            if unit != "", rel.split(separator: "/").count == 1, text.contains("super::") { uses.insert("") }
            uses.remove(unit)
            if unit == "", text.contains("#![forbid(unsafe_code)]") { forbids = true }
            files.append(RustFile(
                path: m + "/src/" + rel,
                lines: text.split(separator: "\n", omittingEmptySubsequences: false).count - 1,
                tests: Scan.count(text, "#[test]"),
                unsafeSites: Scan.count(text, "unsafe {") + Scan.count(text, "unsafe fn") + Scan.count(text, "unsafe impl"),
                unit: unit,
                uses: uses.sorted(),
                generated: rel.hasSuffix("generated.rs") || text.prefix(400).lowercased().contains("@generated")
                    || text.prefix(400).contains("Generated by")))
        }
        crates.append(RustCrate(path: m, deps: deps.sorted(), files: files, forbidsUnsafe: forbids))
    }
    return crates
}
