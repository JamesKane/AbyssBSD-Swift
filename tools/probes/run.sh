#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause
# Runs the compiler probes in this directory on the pinned toolchain (ADR-0002: re-run them on
# every toolchain upgrade, and update README.md). Usage: tools/probes/run.sh
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TC=${ABYSS_TOOLCHAIN:-$(cd "$ROOT" && swiftly use --print-location)}/usr/bin
OUT=$(mktemp -d)
for o in -Onone -O; do
    for case in A B C D E F G; do
        if "$TC/swiftc" $o -D "CASE_$case" "$ROOT/tools/probes/swap-uniquearray-local.swift" -o "$OUT/p" 2>/dev/null; then
            printf '%-6s %s\n' "$o" "$("$OUT/p" "$case" 2>&1 | grep -E 'live after|crashed' | head -1)"
        else
            printf '%-6s %s: the compiler crashed\n' "$o" "$case"
        fi
    done
done
rm -rf "$OUT"
