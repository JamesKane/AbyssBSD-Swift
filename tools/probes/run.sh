#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Runs the compiler probes in this directory on the pinned toolchain (ADR-0002: re-run them on
# every toolchain upgrade, and update README.md). Usage: tools/probes/run.sh
# Every compile and run goes through `cap`: an uncapped Embedded compile once reached 16.7 GB.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PR=$ROOT/tools/probes
TC=${ABYSS_TOOLCHAIN:-$(cd "$ROOT" && swiftly use --print-location)}/usr/bin
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
cap() { systemd-run --user --scope --quiet --collect -p MemoryMax=8G -p MemorySwapMax=0 -p OOMPolicy=continue "$@"; }
# peak MB (maxrss) of a capped command, in $OUT/peak; the command's output passes through.
peak() { cap /usr/bin/time -f '%M' -o "$OUT/peak" "$@"; local rc=$?; PEAK=$(( $(tail -1 "$OUT/peak" 2>/dev/null || echo 0) / 1024 )); return $rc; }
TRIPLES="amd64:x86_64-unknown-none-elf:-mno-red-zone,-mno-sse,-mno-mmx:elf_x86_64 arm64:aarch64-none-none-elf:-mgeneral-regs-only:aarch64elf"
# The driver's Embedded flags (Packages/abyss-devtools/Sources/abyss/main.swift, embeddedFlags).
emb_flags() { # triple cflags(comma-separated)
    EF=(-target "$1" -enable-experimental-feature Embedded -enable-experimental-feature Lifetimes
        -parse-as-library -wmo -Osize -strict-memory-safety -Werror StrictMemorySafety
        -Werror EmbeddedRestrictions -Wwarning PerformanceHints -enforce-exclusivity=unchecked
        -Xfrontend -function-sections -Xcc -std=c23 -Xcc -fPIE -Xcc -ffunction-sections -Xcc -fdata-sections)
    local cs c; IFS=, read -ra cs <<< "$2"; for c in "${cs[@]}"; do EF+=(-Xcc "$c"); done
}
verdict() { printf '%-4s %s\n' "$1" "$2"; }

echo "## swap-uniquearray-local (expected table: README.md)"
for o in -Onone -O; do
    for c in A B C D E F G; do
        if cap "$TC/swiftc" $o -D "CASE_$c" "$PR/swap-uniquearray-local.swift" -o "$OUT/p" 2>/dev/null; then
            printf '%-6s %s\n' "$o" "$(cap "$OUT/p" "$c" 2>&1 | grep -E 'live after|crashed' | head -1)"
        else
            printf '%-6s %s: the compiler crashed\n' "$o" "$c"
        fi
    done
done

echo
echo "## alloc-failure (Embedded-on-host, posix_memalign shim)"
AF=$PR/alloc-failure
cap /usr/bin/cc -fPIE -c "$AF/shim.c" -o "$OUT/shim.o" || echo "shim: cc failed"
for c in A B; do
    if cap "$TC/swiftc" -enable-experimental-feature Embedded -wmo -parse-as-library -Osize -D "CASE_$c" \
        -import-objc-header "$AF/shim.h" "$AF/main.swift" "$OUT/shim.o" -o "$OUT/af$c" 2>"$OUT/af.err"; then
        cap "$OUT/af$c" >"$OUT/af.out" 2>"$OUT/af.log"; rc=$?
        echo "  $c: exit $rc; shim log: $(head -1 "$OUT/af.log" | tr -d '\n')"
        [ "$c" = A ] && { [ $rc = 139 ] && grep -q '(16, 8000)' "$OUT/af.log" && verdict "A" "segfault (139) as expected: PASS" || verdict "A" "FAIL (expected 139 and a request of align 16 size 8000)"; }
        [ "$c" = B ] && { [ $rc = 0 ] && grep -q 'append ok' "$OUT/af.out" && verdict "B" "ran to completion: PASS" || verdict "B" "FAIL (control did not complete)"; }
    else verdict "$c" "FAIL: compile error: $(head -3 "$OUT/af.err")"; fi
done
cap "$TC/swiftc" -enable-experimental-feature Embedded -wmo -parse-as-library -Osize -D CASE_A \
    -import-objc-header "$AF/shim.h" -c "$AF/main.swift" -o "$OUT/af.o" 2>/dev/null
nmline=$("$TC/llvm-nm" "$OUT/af.o" | grep -E ' swift_slowAlloc$')
case "$nmline" in *" W "*) verdict "nm" "swift_slowAlloc is weak ('$nmline'): PASS";; *) verdict "nm" "FAIL: swift_slowAlloc is not weak ('$nmline')";; esac

echo
echo "## deinit-zeroize"
DZ=$PR/deinit-zeroize.swift
H=(-strict-memory-safety -enable-experimental-feature Lifetimes -parse-as-library)
for c in A B; do
    msg=$(cap "$TC/swiftc" "${H[@]}" -D "CASE_$c" "$DZ" -o "$OUT/dz" 2>&1 | grep -m1 'error:')
    case "$c:$msg" in
        A:*"'self' is immutable"*) verdict A "compile error as expected ($msg): PASS" ;;
        B:*"cannot use mutating member on immutable value"*) verdict B "compile error as expected: PASS" ;;
        *) verdict "$c" "FAIL: got '${msg:-no error}'" ;;
    esac
done
for o in -Onone -O; do
    for c in C D E; do
        if cap "$TC/swiftc" "${H[@]}" $o -D "CASE_$c" "$DZ" -o "$OUT/dz" 2>/dev/null; then
            r=$(cap "$OUT/dz" 2>&1)
            case "$c:$r" in
                C:*"unchanged"*|D:*"unchanged"*|E:*"wiped"*) verdict "$c" "$o: $r: PASS" ;;
                *) verdict "$c" "$o: FAIL: $r" ;;
            esac
        else verdict "$c" "$o: FAIL: compile error"; fi
    done
done
# body NAME-REGEX FILE: the disassembly of the functions whose symbol matches, up to the blank line.
body() { "$TC/llvm-objdump" -d -r --no-show-raw-insn "$2" | awk -v re="$1" '$0 ~ "^[0-9a-f]+ <"re".*>:" {f=1} f {print} /^$/ {f=0}'; }
for spec in $TRIPLES; do
    IFS=: read -r arch triple cfl emu <<< "$spec"; emb_flags "$triple" "$cfl"
    for c in F G; do
        cap "$TC/swiftc" "${EF[@]}" -D "CASE_$c" -c "$DZ" -o "$OUT/dz.$arch.$c.o" 2>"$OUT/dz.err" || { verdict "$c" "$arch: FAIL: compile error: $(grep -m1 error: "$OUT/dz.err")"; continue; }
        b=$(body '[$]e4main[0-9]+seal|[$]e4main12seal|[$]e4main11seal' "$OUT/dz.$arch.$c.o")
        calls=$(printf '%s\n' "$b" | grep -cE 'R_.*zero')
        stores=$(printf '%s\n' "$b" | grep -cE 'andq\s+\$0x0,|movq\s+\$0x0,|\bstr\s+xzr|\bstp\s+xzr|\bstr\s+wzr')
        if [ "$c" = F ]; then
            [ "$calls" = 0 ] && [ "$stores" = 0 ] && verdict F "$arch: no call to the wipe and no zero store in seal*: PASS (the wipe is dead-store eliminated)" \
                || verdict F "$arch: FAIL: calls=$calls zero-stores=$stores in seal*"
        else
            [ "$calls" -ge 1 ] && verdict G "$arch: call to the @_optimize(none) wipe present in sealOptNone: PASS" \
                || verdict G "$arch: FAIL: no call to the wipe"
        fi
    done
done

echo
echo "## shared-array (docs/design/SHARED.md, ADR-0009)"
SA=$PR/shared-array
for spec in $TRIPLES; do
    IFS=: read -r arch triple cfl emu <<< "$spec"; emb_flags "$triple" "$cfl"
    o=$OUT/sa/$arch; mkdir -p "$o"
    peak "$TC/swiftc" "${EF[@]}" -module-name Shared -emit-module -emit-module-path "$o/Shared.swiftmodule" -c -o "$o/Shared.o" "$SA"/Shared/*.swift 2>"$o/err" \
        && verdict "$arch" "Shared compiled, peak ${PEAK} MB: PASS" || { verdict "$arch" "Shared FAILED: $(grep -m1 error: "$o/err")"; continue; }
    for mod in Client Rec; do
        peak "$TC/swiftc" "${EF[@]}" -module-name $mod -I "$o" -c -o "$o/$mod.o" "$SA/$mod"/*.swift 2>"$o/err" \
            && verdict "$arch" "$mod compiled, peak ${PEAK} MB: PASS" || { verdict "$arch" "$mod FAILED: $(grep -m1 error: "$o/err")"; continue; }
        "$TC/ld.lld" -m "$emu" --gc-sections -e client_run --unresolved-symbols=ignore-all -o "$o/$mod.img" "$o/$mod.o" "$o/Shared.o" || { verdict "$arch" "$mod link FAILED"; continue; }
        arc=$("$TC/llvm-nm" "$o/$mod.img" | grep -E 'swift_(retain|release|allocObject|initStackObject|bridgeObject|once)|atomic' | awk '{print $NF}' | sort -u | paste -sd' ')
        und=$("$TC/llvm-nm" -u "$o/$mod.img" | awk '{print $NF}' | sort -u)
        bad=$(printf '%s\n' "$und" | grep -vE '^(posix_memalign|free|mem(cpy|set|move|cmp)|__stack_chk_(fail|guard))$' | paste -sd' ')
        [ -z "$arc" ] && [ -z "$bad" ] && verdict "$arch" "$mod image: no ARC/alloc symbols, undefined only {$(echo $und | tr '\n' ' ' | sed 's/ $//')}: PASS" \
            || verdict "$arch" "$mod image: FAIL: ARC/alloc symbols [$arc], unexpected undefined [$bad]"
    done
done
for opt in -Onone -O; do
    o=$OUT/sa/host$opt; mkdir -p "$o"
    HF=(-enable-experimental-feature Lifetimes -strict-memory-safety -Werror StrictMemorySafety -parse-as-library -wmo $opt)
    if cap "$TC/swiftc" "${HF[@]}" -module-name Shared -emit-module -emit-module-path "$o/Shared.swiftmodule" -c -o "$o/Shared.o" "$SA"/Shared/*.swift 2>"$o/err" &&
       cap "$TC/swiftc" "${HF[@]}" -module-name Client -I "$o" "$o/Shared.o" -o "$o/client" "$SA"/Client/*.swift 2>>"$o/err"; then
        r=$(cap "$o/client" 2>&1); echo "$r" | sed "s/^/  host $opt: /"
        case "$r" in *"end: live 0") verdict host "$opt: live count 0 at the end: PASS" ;; *) verdict host "$opt: FAIL: live count not 0" ;; esac
    else verdict host "$opt: FAIL: $(grep -m1 error: "$o/err")"; fi
done
