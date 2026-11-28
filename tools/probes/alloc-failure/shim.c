// SPDX-License-Identifier: BSD-2-Clause
// Not Swift (ADR-0003): this replaces the C library's posix_memalign with one that can be made to
// fail on demand, and a Swift Embedded program cannot define a C-ABI symbol with that exact
// signature and errno semantics without importing it from here.
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
int fail_next = 0;
extern void *aligned_alloc(size_t, size_t);
int posix_memalign(void **out, size_t align, size_t size) {
  if (fail_next) { fprintf(stderr, "shim: failing posix_memalign(%zu, %zu)\n", align, size); return ENOMEM; }
  if (align < sizeof(void*)) align = sizeof(void*);
  *out = aligned_alloc(align, (size + align - 1) / align * align);
  return *out ? 0 : ENOMEM;
}
void set_fail(int v) { fail_next = v; }
