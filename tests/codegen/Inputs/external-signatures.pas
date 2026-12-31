program externalsignatures;
type
  TBig = record
    a, b, c: int64;
  end;
function PickWord(V: word): int64; cdecl; external name 'pick';
function PickSmall(V: smallint): int64; cdecl; external name 'pick';
function SameA(V: smallint; B: boolean): int64; cdecl; external name 'same';
function SameB(V: smallint; B: boolean): int64; cdecl; external name 'same';
procedure Note(P: Pointer); cdecl; external name 'note';
function NoteBig: TBig; cdecl; external name 'note';
function Send(P: Pointer): Pointer; cdecl; external name 'send';
function SendMore(P: Pointer; B: boolean; H: shortint): boolean; cdecl; external name 'send';
function Sum(N: longint): int64; cdecl; external name 'sum';
function SumAll(N: longint): int64; cdecl; varargs; external name 'sum';
var
  s: smallint;
  w: word;
  r: TBig;
begin
  s := -3;
  w := 65533;
  writeln(PickWord(w), PickSmall(s), SameA(s, true), SameB(s, false));
  Note(@s);
  r := NoteBig;
  writeln(Send(@r) = nil, SendMore(nil, true, -1), Sum(0), SumAll(1, int64(5)));
end.
