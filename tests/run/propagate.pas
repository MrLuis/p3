{ The ? operator (objfpc): e? is the value of a TResult (Ok) or a TOption
  (Some); where e is an Err or a None, the function returns it, so a chain
  of calls that may fail needs no test after each one.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/propagate.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/propagate.expected
  RUN: %p3 --mode=objfpc -g %s -o %t.g
  RUN: %t.g | diff - %S/propagate.expected
}
program t1;
uses results;

type
  TIntResult = specialize TResult<longint, string>;
  TPortResult = specialize TResult<word, string>;
  TOptInt = specialize TOption<longint>;

function ParseInt(const S: string): TIntResult;
var n, i: longint;
begin
  if S = '' then Exit(Err('empty'));
  n := 0;
  for i := 1 to Length(S) do
  begin
    if (S[i] < '0') or (S[i] > '9') then Exit(Err('bad digit in ' + S));
    n := n * 10 + Ord(S[i]) - 48;
  end;
  Result := Ok(n);
end;

function ParsePort(const S: string): TPortResult;
begin
  var n := ParseInt(S)?;
  if (n <= 0) or (n > 65535) then
    Exit(Err('port out of range'));
  Result := Ok(word(n));
end;

function Sum(const A, B: string): TIntResult;
begin
  Result := Ok(ParseInt(A)? + ParseInt(B)?);
end;

function FindEven(n: longint): TOptInt;
begin
  if n mod 2 = 0 then Exit(Some(n));
  Result := None;
end;

function Double2(n: longint): TOptInt;
begin
  var e := FindEven(n)?;
  Result := Some(e * 2);
end;

procedure Show(const R: TPortResult);
begin
  case R of
    Ok(v): writeln('ok ', v);
    Err(e): writeln('err ', e);
  end;
end;

var
  i: longint;
  o: TOptInt;
begin
  Show(ParsePort('8080'));
  Show(ParsePort('0'));
  Show(ParsePort('x1'));
  Show(ParsePort(''));
  case Sum('12', '30') of
    Ok(v): writeln('sum ', v);
    Err(e): writeln('sum err ', e);
  end;
  case Sum('12', 'q') of
    Ok(v): writeln('sum ', v);
    Err(e): writeln('sum err ', e);
  end;
  for i := 1 to 4 do
  begin
    o := Double2(i);
    case o of
      Some(v): writeln(i, ' -> ', v);
      None: writeln(i, ' -> none');
    end;
  end;
end.
