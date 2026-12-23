# flip.py FILE same|flip: sets FILE's time far in the past, and for `flip` changes its last byte
# (the size and the time stay: only the bytes tell a copy of a compiler from the other).
import os, sys
path, how = sys.argv[1], sys.argv[2]
if how == "flip":
    with open(path, "r+b") as f:
        f.seek(-1, os.SEEK_END)
        b = f.read(1)
        f.seek(-1, os.SEEK_END)
        f.write(bytes([b[0] ^ 1]))
os.utime(path, (1000000000, 1000000000))
