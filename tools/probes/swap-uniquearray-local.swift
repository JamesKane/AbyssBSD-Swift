// SPDX-License-Identifier: BSD-2-Clause
// New: a reproducer for a Swift 6.4.0 bug (tools/probes/README.md). Run: tools/probes/run.sh
//
// In generic ~Copyable code, swapping a UniqueArray element with a fresh local miscompiles:
// case A double-drops at -Onone and crashes the compiler at -O; case D leaks at -Onone.
// B (concrete), C (take()), E (consuming parameter), F (slot <-> slot) and G (plain inout with
// a local) are correct. Each case is compiled alone (-D CASE_X) and should print 0.

final class Tally { var live = 0 }
struct T: ~Copyable {
    let tally: Tally
    init(_ t: Tally) { tally = t; t.live += 1 }
    deinit { tally.live -= 1 }
}
func filled(_ t: Tally) -> UniqueArray<T?> { var a = UniqueArray<T?>(); for _ in 0..<4 { a.append(T(t)) }; return a }
func run(_ name: StaticString, _ body: (Tally) -> Void) { let t = Tally(); body(t); print(name, "live after (want 0):", t.live) }

#if CASE_A
func moveAll<E: ~Copyable>(_ a: inout UniqueArray<E?>) {
    var b = UniqueArray<E?>(capacity: a.count)
    for i in 0..<a.count { var e: E? = nil; swap(&a[i], &e); b.append(e) }
    a = b
}
run("A generic swap(&array[i], &local), append") { t in var a = filled(t); moveAll(&a) }
#elseif CASE_B
func moveAll(_ a: inout UniqueArray<T?>) {
    var b = UniqueArray<T?>(capacity: a.count)
    for i in 0..<a.count { var e: T? = nil; swap(&a[i], &e); b.append(e) }
    a = b
}
run("B concrete swap(&array[i], &local), append") { t in var a = filled(t); moveAll(&a) }
#elseif CASE_C
func moveAll<E: ~Copyable>(_ a: inout UniqueArray<E?>) {
    var b = UniqueArray<E?>(capacity: a.count)
    for i in 0..<a.count { b.append(a[i].take()) }
    a = b
}
run("C generic take(), append") { t in var a = filled(t); moveAll(&a) }
#elseif CASE_D
func dropAll<E: ~Copyable>(_ a: inout UniqueArray<E?>) {
    for i in 0..<a.count { var e: E? = nil; swap(&a[i], &e) }
}
run("D generic swap(&array[i], &local), drop") { t in var a = filled(t); dropAll(&a) }
#elseif CASE_E
func replace<E: ~Copyable>(_ a: inout UniqueArray<E>, _ i: Int, _ v: consuming E) -> E { swap(&a[i], &v); return v }
run("E generic swap(&array[i], &consumingParam)") { t in
    var a = UniqueArray<T>(); for _ in 0..<3 { a.append(T(t)) }
    let old = replace(&a, 1, T(t)); _ = consume old
}
#elseif CASE_F
func swapAcross<E: ~Copyable>(_ a: inout UniqueArray<E?>, _ b: inout UniqueArray<E?>) {
    for i in 0..<a.count { swap(&a[i], &b[i]) }
}
run("F generic swap(&a[i], &b[i])") { t in
    var a = filled(t); var b = UniqueArray<T?>(); for _ in 0..<4 { b.append(nil) }; swapAcross(&a, &b)
}
#elseif CASE_G
func swapPlain<E: ~Copyable>(_ x: inout E?) { var e: E? = nil; swap(&x, &e) }
run("G generic swap(&inoutOptional, &local), drop") { t in var x: T? = T(t); swapPlain(&x) }
#endif
