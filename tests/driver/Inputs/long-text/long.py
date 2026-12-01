#!/usr/bin/env python3
"""Runs a command with @NAME@ and @DEEP@ in its arguments replaced by the
long name and the deep directory of gen.py (lit's shell has no way to put a
long text on a command line): long.py <command> <argument>..."""
import subprocess
import sys

sys.dont_write_bytecode = True
from gen_names import DEEP, NAME

sys.exit(subprocess.call([a.replace("@NAME@", NAME).replace("@DEEP@", DEEP)
                          for a in sys.argv[1:]]))
