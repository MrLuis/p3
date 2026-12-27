#!/usr/bin/env python3
"""A stand-in for a MinGW-w64 whose ld is binutils' of 2024
(windows-threadvar.test): it links with the real one, then makes one of the
program's base relocations a 32-bit one (HIGHLOW), as that ld does for a use
of a thread variable."""
import struct
import subprocess
import sys

status = subprocess.call(["x86_64-w64-mingw32-gcc"] + sys.argv[1:])
if status or "-o" not in sys.argv:
    sys.exit(status)
path = sys.argv[sys.argv.index("-o") + 1]
data = bytearray(open(path, "rb").read())
pe = struct.unpack_from("<I", data, 0x3C)[0]
sections, opt_size = struct.unpack_from("<H12xH", data, pe + 6)
table = struct.unpack_from("<I", data, pe + 24 + 152)[0]
for i in range(sections):
    va, size, raw = struct.unpack_from("<III", data, pe + 24 + opt_size + 40 * i + 12)
    if va <= table < va + size:
        at = table - va + raw + 8  # the first block's first entry
        entry = struct.unpack_from("<H", data, at)[0]
        assert entry >> 12 == 10, "a DIR64 entry"
        struct.pack_into("<H", data, at, 0x3000 | entry & 0xFFF)
        open(path, "wb").write(data)
        sys.exit(0)
sys.exit("no relocations in " + path)
