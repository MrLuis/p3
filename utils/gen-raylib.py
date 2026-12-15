#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
"""Writes rtl/raylib.pas, p3's binding of raylib, from raylib.h.

  python3 utils/gen-raylib.py path/to/raylib.h [rtl/raylib.pas]

The binding is every `RLAPI` routine of the header (but SetTraceLogCallback,
which takes a va_list callback), its structs as records, its enumerations as
constants, the predefined colors and the callback types, with C's names; the
comment the script writes at the top of the unit says how the types map. To
move to a new raylib release: run it on that raylib.h, read the diff of the
unit, and build examples/raylib.
"""
import re
import sys

src = open(sys.argv[1]).read()
out_path = sys.argv[2] if len(sys.argv) > 2 else "rtl/raylib.pas"

RESERVED = set("""and array as asm begin case class const constructor destructor div do downto
else end except exports file finalization finally for function goto if implementation in
inherited initialization inline interface is label library mod nil not object of on operator
or out packed procedure program property raise record repeat self set shl shr string then
threadvar to try type unit until uses var while with xor async await yield iterator defer
borrowed scope move owned readonly moveonly result exit break continue default index name
absolute""".split())


def pname(n):
    return n + "_" if n.lower() in RESERVED else n


def strip_comments(s):
    s = re.sub(r"/\*.*?\*/", "", s, flags=re.S)
    return re.sub(r"//.*", "", s)


version = re.search(r'#define RAYLIB_VERSION\s+"([^"]+)"', src).group(1)

# ------------------------------------------------------------ the C types
struct_defs = re.findall(r"typedef struct (\w+) \{(.*?)\n\} (\w+);", src, re.S)
structs = [n for _, _, n in struct_defs]
opaque = [m[1] for m in re.findall(r"^typedef struct (\w+) (\w+);", src, re.M)]
aliases = {}        # Quaternion -> Vector4
ptr_typedefs = {}   # ModelAnimPose -> "Transform *"
for m in re.finditer(r"^typedef ([A-Za-z_][\w ]*?)\s*(\*?)\s*(\w+);", src, re.M):
    base, star, name = m.groups()
    if base.split()[0] in ("struct", "enum", "void", "unsigned", "int", "char", "float", "bool"):
        continue
    if star:
        ptr_typedefs[name] = base + " *"
    else:
        aliases[name] = base
callbacks = {}      # name -> (result, params)
for m in re.finditer(r"^typedef (.+?)\(\*(\w+)\)\((.*)\);", src, re.M):
    callbacks[m.group(2)] = (m.group(1).strip(), m.group(3))

SCALAR = {
    "int": "LongInt", "unsigned int": "Cardinal", "unsigned": "Cardinal",
    "unsigned char": "Byte", "char": "Char", "unsigned short": "Word",
    "short": "SmallInt", "float": "Single", "double": "Double", "bool": "Boolean",
    "long": "Int64", "unsigned long": "QWord", "long long": "Int64",
    "unsigned long long": "QWord",
}
NEEDED = {}         # pointer type name -> its pointee, in first-use order


def need_ptr(name, pointee):
    if name not in NEEDED:
        NEEDED[name] = pointee


def pas_type(c, where):
    """The Pascal type of the C type text c (without a name); None: not importable."""
    c = re.sub(r"\b(const|struct|enum)\b", "", c)
    c = re.sub(r"\s+", " ", c).strip()
    stars = c.count("*")
    base = c.replace("*", "").strip()
    while base in ptr_typedefs:           # typedef Transform *ModelAnimPose
        inner = ptr_typedefs[base]
        stars += inner.count("*")
        base = inner.replace("*", "").strip()
    if base in structs or base in aliases:
        elem, stem = "T" + base, base
    elif base in callbacks:
        elem, stem = "T" + base, base
    elif base in SCALAR:
        elem = SCALAR[base]
        stem = elem
    elif base == "void":
        elem, stem = "Pointer", "Pointer"
        stars -= 1                        # void * is Pointer
    elif base in opaque:
        elem, stem = "Pointer", "Pointer"
        stars -= 1
    else:
        raise ValueError(f"{where}: type {c!r}")
    if stars < 0:
        return None
    name = elem
    for d in range(1, stars + 1):
        nd = "P" * d + stem
        if nd != "PChar":                 # (predeclared)
            need_ptr(nd, name)
        name = nd
    return name


# ------------------------------------------------------------------ structs
def parse_fields(body, where):
    fields = []
    for line in strip_comments(body).split(";"):
        line = line.strip()
        if not line:
            continue
        m = re.match(r"(.+?)\s+(\**\s*\w+(?:\[\d+\])?(?:\s*,\s*\**\s*\w+(?:\[\d+\])?)*)$", line, re.S)
        if not m:
            raise ValueError(f"{where}: field {line!r}")
        ctype, names = m.groups()
        ctype = re.sub(r"\s+", " ", ctype).strip()
        for n in names.split(","):
            n = n.strip()
            stars = "*" * n.count("*")
            n = n.replace("*", "").strip()
            dim = None
            dm = re.match(r"(\w+)\[(\d+)\]", n)
            if dm:
                n, dim = dm.group(1), int(dm.group(2))
            fields.append((n, ctype + (" " + stars if stars else ""), dim))
    return fields


struct_text = []
for _, body, tname in struct_defs:
    struct_text.append(f"  T{tname} = record")
    for n, ct, dim in parse_fields(body, tname):
        t = pas_type(ct, tname + "." + n)
        if dim:
            t = f"array[0..{dim - 1}] of {t}"
        struct_text.append(f"    {pname(n)}: {t};")
    struct_text.append("  end;")
    for a, b in aliases.items():      # (an alias follows the struct it names)
        if b == tname:
            struct_text.append(f"  T{a} = T{b};")
    struct_text.append("")

# ---------------------------------------------------------------- callbacks
NULLS = []
callback_text = []
for name, (ret, params) in callbacks.items():
    if "va_list" in params:
        continue
    plist = []
    for part in params.split(","):
        m = re.match(r"(.*?)(\**)(\w+)$", part.strip())
        ct, stars, n = m.group(1).strip(), m.group(2), m.group(3)
        plist.append(f"{pname(n)}: {pas_type(ct + (' ' + stars if stars else ''), name)}")
    r = None if ret == "void" else pas_type(ret, name)
    # (a callback's bool is a Byte: C calls a Pascal routine through it, and
    # only the C types are allowed there)
    plist = [p.replace(": Boolean", ": Byte") for p in plist]
    r = "Byte" if r == "Boolean" else r
    kind = "function" if r else "procedure"
    callback_text.append(f"  T{name} = {kind}({'; '.join(plist)}){': ' + r if r else ''}; cdecl;")
    NULLS.append(name)

# ----------------------------------------------------------------- routines
# A pointer to one struct that the routine changes is a var parameter.
VARNAMES = {"image", "dst", "texture", "mesh", "material", "model", "wave", "camera",
            "list", "collisionpoint"}
STRUCT_NAMES = set(structs) | set(aliases)

routine_text = []
skipped = []
for m in re.finditer(r"^RLAPI\s+(.+?)\s*(\w+)\((.*?)\);[ \t]*(?://[ \t]*(.*))?$", src, re.M):
    ret, name, params, doc = m.groups()
    if "va_list" in params or name == "SetTraceLogCallback":
        skipped.append(name)
        continue
    varargs = False
    plist = []
    if params.strip() not in ("", "void"):
        for part in params.split(","):
            part = part.strip()
            if part == "...":
                varargs = True
                continue
            pm = re.match(r"(.*?)(\**)(\w+)$", part)
            ct, stars, n = pm.group(1).strip(), pm.group(2), pm.group(3)
            full = ct + (" " + stars if stars else "")
            base = re.sub(r"\bconst\b", "", ct).strip()
            if (stars == "*" and "const" not in ct and base in STRUCT_NAMES
                    and n.lower() in VARNAMES):
                plist.append(f"var {pname(n)}: T{base}")
            else:
                plist.append(f"{pname(n)}: {pas_type(full, name)}")
    # the stars of a result stick to the name in C: `char *TextFormat`
    rt = None if ret.strip() == "void" else pas_type(ret, name)
    head = ("function " if rt else "procedure ") + name
    if plist:
        head += "(" + "; ".join(plist) + ")"
    if rt:
        head += ": " + rt
    head += "; cdecl;" + (" varargs;" if varargs else "") + " external 'raylib';"
    routine_text.append((head, (doc or "").strip()))

# ---------------------------------------------------------------- constants
enum_text = []
for body, ename in re.findall(r"typedef enum \{(.*?)\n\} (\w+);", src, re.S):
    enum_text.append((ename, []))
    cur = -1
    for ln in body.split("\n"):
        doc = ""
        if "//" in ln:
            ln, doc = ln.split("//", 1)
        ln = ln.strip().rstrip(",").strip()
        doc = doc.strip()
        if not ln:
            continue
        m = re.match(r"(\w+)\s*(?:=\s*(.+))?$", ln)
        if not m:
            continue
        n, val = m.groups()
        if val is None:
            cur += 1
            text = str(cur)
        else:
            val = val.strip()
            if re.fullmatch(r"[0-9xXa-fA-F<>|() +\-]+", val):
                cur = eval(val)
                text = "$" + val[2:] if val.lower().startswith("0x") and val[2:].isalnum() else str(cur)
            else:
                text = val
        enum_text[-1][1].append((n, text, doc))

aliases_const = re.findall(r"^#define (MOUSE_\w+|MATERIAL_MAP_\w+|SHADER_LOC_MAP_\w+)\s+(\w+)\s*$", src, re.M)
colors = re.findall(
    r"^#define (\w+)\s+CLITERAL\(Color\)\{ *(\d+), *(\d+), *(\d+), *(\d+) *\}\s*(?://\s*(.*))?$",
    src, re.M)

# --------------------------------------------------------------------- write
o = []
w = o.append
w(f"""{{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }}
{{ p3's binding of raylib {version} (raylib.com, github.com/raysan5/raylib; zlib
  license), "a simple and easy-to-use library to enjoy videogames
  programming": imported from raylib.h as `cdecl; external 'raylib'`
  declarations (naming the library after `external` links the program with
  -lraylib). The library is not part of p3: install it (brew install raylib,
  or a release of github.com/raysan5/raylib) and, where the linker does not
  look for it, name its directory in the "libraryPaths" of p3.json (or -L).
  Generated by utils/gen-raylib.py, from the header.

  The names are raylib's: the routines (InitWindow, DrawRectangle, ...), the
  enumerators as integer constants (KEY_SPACE, FLAG_VSYNC_HINT, ...) and the
  predefined colors (RAYWHITE, ...) as constants of type TColor. A struct is
  a record named T<Struct> with its fields as in C (TVector2 = record x, y:
  Single; end; TColor = record r, g, b, a: Byte; end), a pointer to it
  P<Struct>. Records are passed to C and returned by value, as C does on
  each target p3 builds for, so

      DrawRectangleRec(Rec, RED);
      Pos := GetMousePosition;
      if CheckCollisionRecs(A, B) then ...

  read as they do in C. int is LongInt, unsigned int Cardinal, bool Boolean,
  float Single, char * PChar, void * Pointer; a pointer to several values is
  the pointer type of its element (PVector2 for `const Vector2 *points`: pass
  @Pts[0]), and a pointer to the one struct a routine changes (`Image *image`,
  `Mesh *mesh`) is a var parameter.

  Strings. A PChar parameter takes a literal, and PChar(S) a string variable:
  build the text in a string first (a pchar() cast of a string expression
  does not compile). What raylib returns as a PChar (TextFormat, ...) lives
  in its buffers until the next call of that kind.

  printf-like: TraceLog and TextFormat take C's formats and C's varargs (%d
  for a LongInt, %f for a Single or Double, %s for a PChar, ...).

  Callbacks. p3 routines reach C by their name (no @): a callback parameter
  takes the routine's bare name, and the routine is program-level or
  unit-level `cdecl`. The null of each callback type is RAYLIB_NULL_<NAME>,
  where writing a bare nil into a parameter would not compile.

  Lifetimes, as in C. What Load... gives, the program Unload...s (each
  Unload... takes its struct by value); a Texture, Font, Sound, ... lives only
  between InitWindow / InitAudioDevice and CloseWindow / CloseAudioDevice.

  Not imported: SetTraceLogCallback and its callback type, whose va_list is
  not a Pascal type (SetTraceLogLevel and TraceLog are); raymath.h and rlgl.h
  (raymath is inline C: write the few vector routines a game needs, as
  examples/raylib does). RAYLIB_VERSION is the raylib this import was made
  from; the program runs against the raylib it links. }}
unit raylib;

{{$H+}}

interface

const
  RAYLIB_VERSION = '{version}';
  RAYLIB_VERSION_MAJOR = {version.split('.')[0]};
  RAYLIB_VERSION_MINOR = {version.split('.')[1]};
  DEG2RAD = 0.017453292519943295;
  RAD2DEG = 57.29577951308232;
""")
for ename, items in enum_text:
    w(f"\n  {{ {ename} }}")
    for n, text, doc in items:
        w(f"  {n} = {text};" + (f" {{ {doc} }}" if doc else ""))
w("\n  { aliases of enumerators }")
for n, v in aliases_const:
    w(f"  {n} = {v};")

w("\ntype")
w("  { pointer types }")
for name, pointee in NEEDED.items():
    w(f"  {name} = ^{pointee};")
w("\n  { structs }")
for l in struct_text:
    w(l)
if callback_text:
    w("\n  { callbacks }")
    for l in callback_text:
        w(l)

w("\nconst")
w("  { the predefined colors }")
for n, r, g, b, a, doc in colors:
    w(f"  {n}: TColor = (r: {r}; g: {g}; b: {b}; a: {a});" + (f" {{ {doc} }}" if doc else ""))
w("\n  { the null of each callback type }")
for name in NULLS:
    w(f"  RAYLIB_NULL_{name.upper()}: T{name} = nil;")

w("\n{ routines }")
for head, doc in routine_text:
    if doc:
        w(f"{{ {doc} }}")
    w(head)

w("\nimplementation\n\nend.")
open(out_path, "w").write("\n".join(o) + "\n")
print(f"{out_path}: raylib {version}, {len(routine_text)} routines, {len(struct_defs)} structs, "
      f"{sum(len(i) for _, i in enum_text)} enumerators, {len(colors)} colors; skipped {skipped}")
