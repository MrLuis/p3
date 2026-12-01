#!/usr/bin/env python3
"""Checks that the IR declares the external routine of external.pas by its
whole name (grep and FileCheck stop at 255 repetitions): check_symbol.py
<file.ll>."""
import re
import sys

found = re.findall(r"^declare void @(x+)\(\)", open(sys.argv[1]).read(), re.M)
print("declared:", ", ".join("%d x's" % len(n) for n in found) or "nothing")
sys.exit(0 if [len(n) for n in found] == [300] else 1)
