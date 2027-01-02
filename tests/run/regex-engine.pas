{ Unit regex: linear-time Thompson NFA regular expressions.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/regex-engine.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/regex-engine.expected
}
{$H+}
program regex_test;
uses SysUtils, regex;

var
  R: TRegex;
  M: TRegexMatch;
  All: TRegexMatchArray;
  Parts: TRegexStringArray;
  I: Integer;
  Redos: string;
  Caught: Boolean;
begin
  R := TRegex.Create('^[a-z0-9_]+@[a-z]+\.com$');
  WriteLn('email1=', R.MatchesFull('alice_42@example.com'));
  WriteLn('email2=', R.MatchesFull('Alice@example.com'));
  WriteLn('email3=', R.MatchesFull('alice@example.org'));
  R.Free;

  R := TRegex.Create('hello', True);
  WriteLn('ci=', R.IsMatch('Well, HELLO world!'));
  R.Free;

  R := TRegex.Create('\d+');
  M := R.Find('abc 123 def 456');
  WriteLn('find=', M.Matched, ' pos=', M.StartPos, ' len=', M.Len, ' text=', M.Text);
  All := R.FindAll('abc 123 def 456 ghi 7');
  WriteLn('findall count=', Length(All));
  for I := 0 to High(All) do
    WriteLn('  [', I, ']=', All[I].Text, '@', All[I].StartPos);
  WriteLn('repfirst=', R.ReplaceFirst('a1 b2 c3', '#'));
  WriteLn('repall=', R.Replace('a1 b2 c3', '#'));
  R.Free;

  R := TRegex.Create('\s*,\s*');
  Parts := R.Split('one, two ,three,  four');
  WriteLn('split count=', Length(Parts), ' -> ', Parts[0], '|', Parts[1], '|', Parts[2], '|', Parts[3]);
  R.Free;

  { ReDoS immunity check: linear time on classic exponential pattern }
  Redos := '';
  for I := 1 to 60 do
    Redos := Redos + 'a';
  R := TRegex.Create('^(a+)+b$');
  WriteLn('redos=', R.MatchesFull(Redos));
  R.Free;

  { Syntax error }
  Caught := False;
  try
    R := TRegex.Create('[abc');
  except
    on E: ERegexError do
      Caught := True;
  end;
  WriteLn('badclass=', Caught);
end.
