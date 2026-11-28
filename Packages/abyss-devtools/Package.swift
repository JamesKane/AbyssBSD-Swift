// swift-tools-version:6.2
// SPDX-License-Identifier: BSD-2-Clause
import PackageDescription

// Tier [host] (ADR-0004): full Swift with Foundation. `abyss` is the build
// driver (ADR-0008), the successor to AbyssBSD-Rust's `cargo xtask`.
let package = Package(
    name: "abyss-devtools",
    products: [.executable(name: "abyss", targets: ["abyss"])],
    targets: [
        .target(name: "TableGen"),
        // The port's planner: slicing, generated manifests, the ledger (docs/PORTING_SPEC.md).
        .target(name: "PortPlan"),
        .executableTarget(name: "abyss", dependencies: ["TableGen", "PortPlan"]),
        .testTarget(name: "TableGenTests", dependencies: ["TableGen"]),
        .testTarget(name: "PortPlanTests", dependencies: ["PortPlan"]),
    ]
)
