program main;
uses sysutils, texts;
resourcestring
  SEmpty = '';
const
  Three = 3;
  Copied: ansistring = 'copied';
resourcestring
  SLater = 'later';
  SMore = 'more';
var
  S: ansistring;
  P: pchar;
  resourcestring: integer; { (not a reserved word) }

procedure Show(C: char); overload;
begin
  writeln('char ', C);
end;

procedure Show(const T: ansistring); overload;
begin
  writeln('string ', T);
end;

function Local: ansistring;
resourcestring
  SLocal = 'local';
begin
  Result := SLocal;
end;

begin
  Show(SX);
  Show(texts.SX);
  writeln(Format(SHello, ['you']), ' ', SBoth, ' [', SEmpty, ']', Length(SLater), SLater[1]);
  Tell;
  S := SX;
  S := S + SMore + Local;
  writeln(S, ' ', SX = 'x', ' ', SLater < SMore);
  S := SMore;
  S[1] := 'M'; { (its own copy) }
  writeln(S, ' ', SMore);
  P := PChar(SLater);
  writeln(P);
  try
    raise Exception.CreateFmt(SHello, ['error']);
  except
    on E: Exception do
      writeln(E.Message);
  end;
  resourcestring := Three;
  writeln(resourcestring, Copied);
end.
