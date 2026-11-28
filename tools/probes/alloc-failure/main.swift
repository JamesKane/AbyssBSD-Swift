// SPDX-License-Identifier: BSD-2-Clause
func say(_ s: StaticString) { s.withUTF8Buffer { for b in $0 { _ = putchar(Int32(b)) } }; _ = putchar(10) }
@main struct M { static func main() {
  var a = UniqueArray<Int>()
  a.reserveCapacity(4); a.append(1)
  say("reserved 4 ok")
#if CASE_A
  set_fail(1)   // A: the next posix_memalign fails; B (control): it never does
#endif
  a.reserveCapacity(1000)
  say("after reserve: still running")
  a.append(2)
  say("append ok")
} }
