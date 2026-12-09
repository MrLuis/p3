{ The ? operator with managed values, in a method, in a loop, and in a try
  statement (whose finally part runs when ? returns early).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/propagate-flow.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/propagate-flow.expected
}
program t2;
uses sysutils, results;
type
  TSR = specialize TResult<string, string>;
  TL = class
    function Part(const s: string): TSR;
    function Both(const a, b: string): TSR;
  end;
function TL.Part(const s: string): TSR;
begin
  if s = '' then Exit(Err('empty part'));
  Result := Ok(s + '!');
end;
function TL.Both(const a, b: string): TSR;
var acc: string;
begin
  acc := '';
  try
    acc := Part(a)? + Part(b)?;
    Result := Ok(acc);
  finally
    writeln('cleanup ', acc);
  end;
end;
function Loop(l: TL; n: longint): TSR;
var i: longint; s: string;
begin
  s := '';
  for i := 1 to n do
    s := s + l.Part(IntToStr(i mod 3))? + ',';
  Result := Ok(s);
end;
var l: TL;
begin
  l := TL.Create;
  case l.Both('a', 'b') of Ok(v): writeln(v); Err(e): writeln('E ', e); end;
  case l.Both('a', '') of Ok(v): writeln(v); Err(e): writeln('E ', e); end;
  case Loop(l, 2) of Ok(v): writeln(v); Err(e): writeln('E ', e); end;
  case Loop(l, 5) of Ok(v): writeln(v); Err(e): writeln('E ', e); end;
end.
