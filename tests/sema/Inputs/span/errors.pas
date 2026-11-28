program span_errors;
type
  TS = specialize TSpan<Byte>;
  TR = specialize TReadOnlySpan<Byte>;
  TP = ^TS;
  TA = array[0..1] of TS;
  TD = array of TS;
  TRec = record
    f: TS;
  end;

var
  g: TS;

function RetSpan: TS;
begin
end;

procedure Test(ro: specialize TReadOnlySpan<Byte>; roChar: specialize TReadOnlySpan<Char>;
               rwChar: specialize TSpan<Char>; const roArr: array of Byte);
var
  sa: ansistring;
  ss: string[10];
  sp: TS;
begin
  sa := 'hi';
  ss := 'lo';
  ro[0] := 1;
  sp := ro;
  rwChar := sa;
  rwChar := ss;
  rwChar := 'lit';
  sp := roArr;
  SpanFill(ro, 0);
  SpanFill(sa, 'x');
  SpanCopy(sa, ro);
  SpanCopy(sa, sa);
end;

begin
  g := g;
end.
