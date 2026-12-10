#!/usr/bin/env python3
# Every identifier written in a source file has an entry in p3-lsp's symbol
# index (a declaration or a use of one), except those the test lists.
#
#   coverage.py SERVER FILE [--allow name,name,...] [-- server options]
#
# Prints "line:col name" for each identifier with no entry; nothing if all
# are covered. (Keywords are not identifiers; predeclared names such as
# writeln and integer have no declaration in a file, so they are allowed.)
import re
import subprocess
import sys

KEYWORDS = set("""and array begin case const div do downto else end file for function goto if in
label mod nil not of or packed procedure program record repeat set then to type until var while
with unit interface implementation uses initialization finalization string shl shr xor inline asm
object constructor destructor class inherited is as property try except finally raise
async await autofree bitpacked borrowed break checked compiletime cvar defer explicit external forward
generator generic helper iterator move moveonly operator otherwise overload owned partial private
protected public published readonly reference rtlproc scope specialize static strict unchecked unsafe
varargs vector default out on at absolute constref yield read write index stored name message
virtual override abstract reintroduce cdecl stdcall""".split())

server, path = sys.argv[1], sys.argv[2]
rest = sys.argv[3:]
allow = set()
extra = []
if "--allow" in rest:
    i = rest.index("--allow")
    allow = set(x.lower() for x in rest[i + 1].split(","))
    rest = rest[:i] + rest[i + 2:]
if "--" in rest:
    extra = rest[rest.index("--") + 1:]

text = open(path, encoding="utf-8").read()

def identifiers(src):
    """(line, col, name) of the identifiers outside comments and strings."""
    i, line, col0 = 0, 1, 0
    n = len(src)
    out = []
    code_depth = []  # open ${ in a template
    in_tpl = False
    while i < n:
        c = src[i]
        if c == "\n":
            line += 1
            col0 = i + 1
            i += 1
        elif in_tpl:
            if c == "`":
                in_tpl = False
                i += 1
            elif c == "$" and src[i + 1:i + 2] == "{":
                in_tpl = False
                code_depth.append(1)
                i += 2
            else:
                i += 1
        elif c == "{":
            if code_depth:
                code_depth[-1] += 1
                i += 1
            else:
                j = src.index("}", i)
                line += src.count("\n", i, j)
                if "\n" in src[i:j]:
                    col0 = src.rindex("\n", i, j) + 1
                i = j + 1
        elif c == "}" and code_depth:
            code_depth[-1] -= 1
            i += 1
            if code_depth[-1] == 0:
                code_depth.pop()
                in_tpl = True
        elif src.startswith("(*", i):
            j = src.index("*)", i)
            line += src.count("\n", i, j)
            if "\n" in src[i:j]:
                col0 = src.rindex("\n", i, j) + 1
            i = j + 2
        elif src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif c == "'":
            i += 1
            while i < n:
                if src[i] == "'":
                    if src[i + 1:i + 2] == "'":
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
        elif c == "`":
            in_tpl = True
            i += 1
        elif c == "$" or c == "#":
            i += 1
            while i < n and (src[i].isalnum()):
                i += 1
        elif c.isdigit():
            while i < n and (src[i].isalnum() or src[i] == "."
                             and src[i + 1:i + 2].isdigit()):
                i += 1
        elif c.isalpha() or c == "_":
            j = i
            while j < n and (src[j].isalnum() or src[j] == "_"):
                j += 1
            out.append((line, i - col0 + 1, src[i:j]))
            i = j
        else:
            i += 1
    return out

p = subprocess.run([server, "--dump-index", path] + extra, capture_output=True, text=True)
if p.returncode != 0:
    print("p3-lsp failed: " + p.stderr.strip())
    sys.exit(1)
base = path.replace("\\", "/").split("/")[-1]
covered = set()
for l in p.stdout.splitlines():
    m = re.match(r"ref (\S+):(\d+):(\d+) ", l)
    if m and m.group(1) == base:
        covered.add((int(m.group(2)), int(m.group(3))))
    m = re.match(r"def \S+ \S+ (\S+):(\d+):(\d+) ", l)
    if m and m.group(1) == base:
        covered.add((int(m.group(2)), int(m.group(3))))
for line, col, name in identifiers(text):
    low = name.lower()
    if low in KEYWORDS or low in allow or (line, col) in covered:
        continue
    print("%d:%d %s" % (line, col, name))
