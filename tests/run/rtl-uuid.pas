{ p3's Uuid unit (RFC 9562): text forms and parsing, version and variant, the
  time in a version 7 UUID, comparison; random ones (UuidV4, UuidV7) have the
  right version and variant bits, are different, and version 7 ones made
  later sort after earlier ones.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/rtl-uuid.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/rtl-uuid.expected
}
program rtluuid;
uses sysutils, uuid;

function unix_ms: int64; cdecl; external name '__pas_sys_unix_ms';

procedure Show(const s: string);
var
  u: TGUID;
begin
  if TryStrToUuid(s, u) then
    writeln('[', s, '] ', UuidToStr(u), ' v', UuidVersion(u), ' variant ',
            UuidVariant(u), ' time ', UuidTimeMs(u))
  else
    writeln('[', s, '] not a UUID');
end;

var
  a, b, c: TGUID;
  i, j: longint;
  ok: boolean;
  t0, t1: int64;
  ids: array[0..499] of TGUID;
begin
  { RFC 9562 appendix examples, and other forms }
  Show('919108f7-52d1-4320-9bac-f847db4148a8');
  Show('C232AB00-9414-11EC-B3C8-9F6BDECED846');
  Show('017F22E2-79B0-7CC3-98C4-DC0C0C07398F');
  Show('{017f22e2-79b0-7cc3-98c4-dc0c0c07398f}');
  Show('017f22e279b07cc398c4dc0c0c07398f');
  Show('017f22e2-79b0-7cc3-98c4-dc0c0c07398');
  Show('017f22e2-79b0-7cc3-98c4-dc0c0c07398g');
  Show('017f22e2_79b0_7cc3_98c4_dc0c0c07398f');
  Show('{017f22e2-79b0-7cc3-98c4-dc0c0c07398f');
  Show('');
  writeln(UuidToStr(NilUuid), ' ', UuidIsNil(NilUuid), ' ',
          UuidIsNil(StrToUuid('00000000-0000-0000-0000-000000000001')));
  writeln(UuidToStr(MaxUuid), ' v', UuidVersion(MaxUuid), ' variant ',
          UuidVariant(MaxUuid));
  writeln(UuidVariant(StrToUuid('00000000-0000-0000-0000-000000000000')), ' ',
          UuidVariant(StrToUuid('00000000-0000-0000-8000-000000000000')), ' ',
          UuidVariant(StrToUuid('00000000-0000-0000-c000-000000000000')));
  try
    a := StrToUuid('nonsense');
  except
    on E: Exception do
      writeln(E.ClassName, ': ', E.Message);
  end;

  { UuidCompare is in byte order }
  a := StrToUuid('00000000-0000-0000-0000-000000000001');
  b := StrToUuid('00000000-0000-0000-0000-000000000002');
  c := StrToUuid('00000001-0000-0000-0000-000000000000');
  writeln(UuidCompare(a, b), ' ', UuidCompare(b, a), ' ', UuidCompare(a, a),
          ' ', UuidCompare(b, c), ' ', UuidCompare(c, MaxUuid));
  writeln(UuidCompare(StrToUuid('8fffffff-ffff-ffff-ffff-ffffffffffff'),
                      StrToUuid('9fffffff-ffff-ffff-ffff-ffffffffffff')));

  { random UUIDs: shape, and different }
  ok := true;
  for i := 0 to 499 do
  begin
    ids[i] := UuidV4;
    if (UuidVersion(ids[i]) <> 4) or (UuidVariant(ids[i]) <> 2) or
       (Length(UuidToStr(ids[i])) <> 36) or
       not TryStrToUuid(UuidToStr(ids[i]), a) or (UuidCompare(a, ids[i]) <> 0) then
      ok := false;
  end;
  for i := 0 to 499 do
    for j := 0 to i - 1 do
      if UuidCompare(ids[i], ids[j]) = 0 then
        ok := false;
  writeln('v4 ', ok);

  { version 7: made now, and later ones sort later }
  ok := true;
  t0 := unix_ms;
  a := UuidV7;
  t1 := unix_ms;
  if (UuidVersion(a) <> 7) or (UuidVariant(a) <> 2) or
     (UuidTimeMs(a) < t0) or (UuidTimeMs(a) > t1) then
    ok := false;
  Sleep(5);
  b := UuidV7;
  if (UuidCompare(a, b) >= 0) or (UuidTimeMs(b) <= UuidTimeMs(a)) then
    ok := false;
  for i := 0 to 499 do
  begin
    ids[i] := UuidV7;
    for j := 0 to i - 1 do
      if UuidCompare(ids[i], ids[j]) = 0 then
        ok := false;
  end;
  writeln('v7 ', ok);
end.
