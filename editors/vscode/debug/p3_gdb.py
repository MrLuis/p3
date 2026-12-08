# GDB pretty-printers for P3 values: ansistring, short strings, "array of T"
# and TSpan<T>.
# Loaded by the P3 debug provider (cppdbg backend): source p3_gdb.py
# Layouts (runtime/ansi.c): a string points at its characters, with the
# length (int64) at p-8 and the reference count at p-16 (-1: a literal).
# A dynamic array points at its elements, with refs at p-32, length at p-24
# and capacity at p-8.
import gdb

MAX_CHILDREN = 1000
MAX_CHARS = 4096


def _i64(addr):
    return int(gdb.Value(addr).cast(gdb.lookup_type('long long').pointer()).dereference())


def _read(addr, n):
    return bytes(gdb.selected_inferior().read_memory(addr, n))


class AnsiStringPrinter:
    def __init__(self, val):
        self.val = val

    def to_string(self):
        p = int(self.val.cast(gdb.lookup_type('unsigned long')))
        if p == 0:
            return "'' (length=0)"
        try:
            n = _i64(p - 8)
            data = _read(p, min(max(n, 0), MAX_CHARS))
        except gdb.error:
            return '<invalid string>'
        text = data.decode('utf-8', errors='replace').replace("'", "''")
        more = '...' if n > MAX_CHARS else ''
        return "'%s%s' (length=%d)" % (text, more, n)


class ShortStringPrinter:
    def __init__(self, val):
        self.val = val

    def to_string(self):
        n = int(self.val['length'])
        chars = self.val['chars']
        # (a variable not yet assigned can hold any length)
        shown = min(n, chars.type.sizeof)
        text = bytes(int(chars[i + 1]) for i in range(shown)).decode('utf-8', errors='replace')
        return "'%s' (length=%d)" % (text.replace("'", "''"), n)


class DynArrayPrinter:
    def __init__(self, val):
        self.val = val
        self.p = int(val.cast(gdb.lookup_type('unsigned long')))
        self.elem = val.type.strip_typedefs().target()

    def _len(self):
        return 0 if self.p == 0 else _i64(self.p - 24)

    def to_string(self):
        try:
            return '[] (length=0)' if self.p == 0 else 'array (length=%d)' % self._len()
        except gdb.error:
            return '<invalid array>'

    def children(self):
        if self.p == 0:
            return
        n = min(self._len(), MAX_CHILDREN)
        base = gdb.Value(self.p).cast(self.elem.pointer())
        for i in range(n):
            yield '[%d]' % i, (base + i).dereference()

    def display_hint(self):
        return 'array'


class SpanPrinter:
    def __init__(self, val):
        self.val = val

    def to_string(self):
        return 'span (count=%d)' % int(self.val['count'])

    def children(self):
        n = min(int(self.val['count']), MAX_CHILDREN)
        data = self.val['data']
        for i in range(n):
            yield '[%d]' % i, (data + i).dereference()

    def display_hint(self):
        return 'array'


def lookup(val):
    t = val.type
    name = t.name or ''
    if name == 'ansistring':
        return AnsiStringPrinter(val)
    if name.startswith('array of '):
        return DynArrayPrinter(val)
    base = t.strip_typedefs()
    if base.code == gdb.TYPE_CODE_STRUCT and (base.tag or '').startswith('shortstring<'):
        return ShortStringPrinter(val)
    if base.code == gdb.TYPE_CODE_STRUCT and (base.tag or '').lower().startswith(('tspan', 'treadonlyspan')):
        return SpanPrinter(val)
    return None


def register(objfile=None):
    (objfile or gdb).pretty_printers.append(lookup)


register()
