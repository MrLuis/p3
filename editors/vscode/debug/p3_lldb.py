# LLDB summaries and synthetic children for P3 values: ansistring, short
# strings, "array of T" and TSpan<T>. Loaded by the P3 debug provider:
#   command script import p3_lldb.py
# Layouts (runtime/ansi.c): a string points at its characters, with the
# length (int64) at p-8; a dynamic array points at its elements, with the
# length (int64) at p-24. A short string is a structure: the length byte,
# then the characters.
import lldb

MAX_CHILDREN = 1000
MAX_CHARS = 4096


def _read_i64(process, addr):
    err = lldb.SBError()
    v = process.ReadUnsignedFromMemory(addr, 8, err)
    return None if err.Fail() else (v - (1 << 64) if v >= (1 << 63) else v)


def ansistring_summary(valobj, _dict):
    process = valobj.GetProcess()
    p = valobj.GetValueAsUnsigned(0)
    if p == 0:
        return "'' (length=0)"
    n = _read_i64(process, p - 8)
    if n is None:
        return '<invalid string>'
    err = lldb.SBError()
    data = process.ReadMemory(p, min(max(n, 0), MAX_CHARS), err)
    if err.Fail():
        return '<invalid string>'
    text = data.decode('utf-8', errors='replace').replace("'", "''")
    return "'%s%s' (length=%d)" % (text, '...' if n > MAX_CHARS else '', n)


def shortstring_summary(valobj, _dict):
    raw = valobj.GetNonSyntheticValue()
    n = raw.GetChildMemberWithName('length').GetValueAsUnsigned(0)
    chars = raw.GetChildMemberWithName('chars')
    # (a variable not yet assigned can hold any length)
    shown = min(n, chars.GetType().GetByteSize())
    data = chars.GetData()
    err = lldb.SBError()
    text = bytes(data.GetUnsignedInt8(err, i) for i in range(shown))
    return "'%s' (length=%d)" % (text.decode('utf-8', errors='replace').replace("'", "''"), n)


class DynArrayChildren:
    def __init__(self, valobj, _dict):
        self.valobj = valobj
        self.update()

    def update(self):
        self.p = self.valobj.GetValueAsUnsigned(0)
        self.elem = self.valobj.GetType().GetCanonicalType().GetPointeeType()
        self.size = self.elem.GetByteSize()
        n = _read_i64(self.valobj.GetProcess(), self.p - 24) if self.p else 0
        self.n = min(n or 0, MAX_CHILDREN)
        return False

    def num_children(self):
        return self.n

    def get_child_at_index(self, i):
        if i < 0 or i >= self.n:
            return None
        return self.valobj.CreateValueFromAddress('[%d]' % i, self.p + i * self.size, self.elem)

    def has_children(self):
        return self.n > 0


def dynarray_summary(valobj, _dict):
    p = valobj.GetValueAsUnsigned(0)
    n = _read_i64(valobj.GetProcess(), p - 24) if p else 0
    return '[] (length=0)' if not n else 'array (length=%d)' % n


class SpanChildren:
    def __init__(self, valobj, _dict):
        self.valobj = valobj
        self.update()

    def update(self):
        self.data = self.valobj.GetChildMemberWithName('data')
        self.elem = self.data.GetType().GetPointeeType()
        self.size = self.elem.GetByteSize()
        self.n = min(self.valobj.GetChildMemberWithName('count').GetValueAsSigned(0), MAX_CHILDREN)
        return False

    def num_children(self):
        return self.n

    def get_child_at_index(self, i):
        if i < 0 or i >= self.n:
            return None
        return self.valobj.CreateValueFromAddress('[%d]' % i, self.data.GetValueAsUnsigned(0) + i * self.size, self.elem)

    def has_children(self):
        return self.n > 0


def span_summary(valobj, _dict):
    return 'span (count=%d)' % valobj.GetChildMemberWithName('count').GetValueAsSigned(0)


def __lldb_init_module(debugger, _dict):
    m = __name__
    cmd = debugger.HandleCommand
    cmd('type summary add -x "^ansistring$" -F %s.ansistring_summary' % m)
    cmd('type summary add -x "^shortstring<" -F %s.shortstring_summary' % m)
    cmd('type summary add -x "^array of " -F %s.dynarray_summary' % m)
    cmd('type synthetic add -x "^array of " --python-class %s.DynArrayChildren' % m)
    cmd('type summary add -x "^(TSpan|TReadOnlySpan)" -F %s.span_summary' % m)
    cmd('type synthetic add -x "^(TSpan|TReadOnlySpan)" --python-class %s.SpanChildren' % m)
