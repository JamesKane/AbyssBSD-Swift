/* SPDX-License-Identifier: BSD-2-Clause */
/* Not Swift (ADR-0003): a C header is how main.swift imports the shim's set_fail and putchar;
   the shim itself must interpose the C library's posix_memalign, which Swift cannot define. */
int putchar(int);
void set_fail(int);
