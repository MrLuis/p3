{ p3's SysUtils GUID routines: output identical to Free Pascal 3.2.2's
  (fpc -Mobjfpc -Sh-): GUIDToString (braces, upper case), StringToGUID and its
  EConvertError for text that is not a GUID, IsEqualGUID, and CreateGUID, a
  random (version 4, variant 10) GUID.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/rtl-guid.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/rtl-guid.expected
}
program rtlguid;
uses sysutils;

procedure T(const s: string);
var
  g: TGUID;
  ok: boolean;
begin
  ok := true;
  try
    g := StringToGUID(s);
  except
    on E: Exception do
    begin
      writeln('[', s, '] ', E.ClassName, ': ', E.Message);
      ok := false;
    end;
  end;
  if ok then
    writeln('[', s, '] ', GUIDToString(g));
end;

var
  g, h: TGUID;
  r, i: longint;
  distinct: boolean;
  seen: array[0..99] of string;
begin
  T('{01234567-89AB-CDEF-0123-456789ABCDEF}');
  T('{deadbeef-cafe-f00d-a1b2-c3d4e5f60718}');
  T('01234567-89AB-CDEF-0123-456789ABCDEF');
  T('{01234567-89AB-CDEF-0123-456789ABCDE}');
  T('{01234567-89AB-CDEF-0123-456789ABCDEFG}');
  T('{0123456789AB-CDEF-0123-456789ABCDEF}');
  T('{0123456Z-89AB-CDEF-0123-456789ABCDEF}');
  T('');
  T('{}');
  T('{01234567-89AB-CDEF-0123-456789ABCDEF');
  writeln(IsEqualGUID(StringToGUID('{01234567-89AB-CDEF-0123-456789ABCDEF}'),
                      StringToGUID('{01234567-89ab-cdef-0123-456789abcdef}')));
  writeln(IsEqualGUID(StringToGUID('{01234567-89AB-CDEF-0123-456789ABCDEF}'),
                      StringToGUID('{01234567-89AB-CDEF-0123-456789ABCDE0}')));
  FillChar(g, SizeOf(g), 0);
  writeln(GUIDToString(g));
  writeln(SizeOf(TGUID));
  r := CreateGUID(g);
  writeln(r);
  CreateGUID(h);
  writeln(IsEqualGUID(g, h));
  writeln(g.D3 shr 12, ' ', g.D4[0] shr 6);
  writeln(Length(GUIDToString(g)));
  writeln(GUIDToString(g)[1], GUIDToString(g)[10], GUIDToString(g)[38]);
  { a hundred made ones are all different, and each is a version 4 GUID }
  distinct := true;
  for i := 0 to 99 do
  begin
    CreateGUID(g);
    seen[i] := GUIDToString(g);
    if (g.D3 shr 12 <> 4) or (g.D4[0] shr 6 <> 2) then
      distinct := false;
  end;
  for i := 1 to 99 do
    if seen[i] = seen[i - 1] then
      distinct := false;
  writeln(distinct);
end.
