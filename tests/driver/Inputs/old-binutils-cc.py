#!/usr/bin/env python3
"""A stand-in for a MinGW-w64 whose ld is binutils' of 2024
(windows-threadvar.test): it links with the real one, then makes one of the
program's base relocations a 32-bit one (HIGHLOW), as that ld does for a use
of a thread variable. Under the name cc32 it is the one for 32-bit Windows, where
the use is of an offset in .tls."""
import os
import struct
import subprocess
import sys

is32 = os.path.basename(sys.argv[0]) == "cc32"
gcc = "i686-w64-mingw32-gcc" if is32 else "x86_64-w64-mingw32-gcc"
status = subprocess.call([gcc] + sys.argv[1:])
if status or "-o" not in sys.argv:
    sys.exit(status)
path = sys.argv[sys.argv.index("-o") + 1]
data = bytearray(open(path, "rb").read())
pe = struct.unpack_from("<I", data, 0x3C)[0]
sections, opt_size = struct.unpack_from("<H12xH", data, pe + 6)
table = struct.unpack_from("<I", data, pe + 24 + (136 if is32 else 152))[0]
if is32:  # the first entry becomes one for a value of 4 in the same page
    mem = []
    for i in range(sections):
        at = pe + 24 + opt_size + 40 * i
        mem.append(struct.unpack_from("<III", data, at + 12))
    raw_of = lambda a: next(a - v + r for v, s, r in mem if v <= a < v + s)
    page = struct.unpack_from("<I", data, raw_of(table))[0]
    start = raw_of(page)
    use = data.index(struct.pack("<I", 4), start, start + 4096) - start
    struct.pack_into("<H", data, raw_of(table) + 8, 0x3000 | use)
    open(path, "wb").write(data)
    sys.exit(0)
# the first DIR64 entry of any block (an ld that is itself an old one, 2.38 for
# one, wrote HIGHLOW ones before it)
left = struct.unpack_from("<I", data, pe + 24 + 156)[0]
for i in range(sections):
    va, size, raw = struct.unpack_from("<III", data, pe + 24 + opt_size + 40 * i + 12)
    if va <= table < va + size:
        block = table - va + raw
        while left >= 8:  # a page, the block's size, its entries
            size = struct.unpack_from("<I", data, block + 4)[0]
            for at in range(block + 8, block + size, 2):
                entry = struct.unpack_from("<H", data, at)[0]
                if entry >> 12 == 10:
                    struct.pack_into("<H", data, at, 0x3000 | entry & 0xFFF)
                    open(path, "wb").write(data)
                    sys.exit(0)
            block += size
            left -= size
        sys.exit("no DIR64 relocation in " + path)
sys.exit("no relocations in " + path)
