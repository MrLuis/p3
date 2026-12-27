#!/usr/bin/env python3
"""tls-relocations.py EXE: of the places that Windows corrects as it loads a
32-bit program, how many have an address, and how many an offset in .tls."""
import struct
import sys

data = open(sys.argv[1], "rb").read()


def u32(at):
    return struct.unpack_from("<I", data, at)[0]


pe = u32(0x3C)
count, opt_size = struct.unpack_from("<H12xH", data, pe + 6)
base = u32(pe + 24 + 28)
sections = []
for i in range(count):
    at = pe + 24 + opt_size + 40 * i
    name = data[at:at + 8].rstrip(b"\0")
    sections.append((name, u32(at + 8), u32(at + 12), u32(at + 16), u32(at + 20)))
tls = next(s[1] for s in sections if s[0] == b".tls")


def raw_of(address):
    return next(address - va + raw for _, _, va, size, raw in sections
                if va <= address < va + size)


table, left = u32(pe + 24 + 136), u32(pe + 24 + 140)
at, addresses, offsets, other = raw_of(table), 0, 0, 0
while left >= 8:
    page, size = u32(at), u32(at + 4)
    for e in range(at + 8, at + size, 2):
        entry = struct.unpack_from("<H", data, e)[0]
        if entry >> 12 == 3:
            value = u32(raw_of(page + (entry & 0xFFF)))
            addresses += value >= base
            offsets += value < tls
            other += tls <= value < base
    at += size
    left -= size
print("addresses:", "some" if addresses > 100 else addresses)
print("offsets in .tls:", offsets)
print("other:", other)
