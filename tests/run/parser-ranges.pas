{ TJsonReader and TXmlReader over a range of a text read what they read in a
  copy of that range, wherever it starts and ends (also in the middle of an
  escape, a comment or a character), and never what follows it. A length past
  the end of the text, maxint too, is the rest of the text.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | FileCheck %s
  CHECK: json rest: 5 tokens
  CHECK: xml rest: 3 tokens
  CHECK: json past the end: 0 tokens, error
  CHECK: xml past the end: 0 tokens, error
  CHECK: 0 differ
}
{$H+}
program parserranges;

uses sysutils, json, xml;

const
  JsonText = '  {"name": "a long enough string to fill a block", "e": "x\u00e9\ud83d\ude00\n",' +
             '        "n": [1, -2.5e3, true, null], "u": "'#$C3#$A9#$E2#$82#$AC#$F0#$9F#$98#$80'"}  ';
  XmlText = '<?xml version="1.0"?><!-- a comment of some length --><a k="v &amp; w" l=''12345678901234567''>' +
            'text that is long enough &lt; '#$C3#$A9#$E2#$82#$AC'<![CDATA[ some ]] data ]]><b/><?pi x y?></a> ';

var
  Bad: Integer;

{ what reading gives: the tokens with where they are, then the error }
function JsonRun(const T: string; Start, Len, Base: Integer): string;
var
  R: TJsonReader;
begin
  Result := '';
  R := TJsonReader.CreateRange(T, Start, Len);
  try
    try
      while R.Read do
      begin
        Result := Result + IntToStr(Ord(R.Token)) + ':' + IntToStr(R.TokenStart - Base);
        { (at a bracket TokenStop is still the end of the last value) }
        if not (R.Token in [jtBeginObject, jtEndObject, jtBeginArray, jtEndArray]) then
          Result := Result + '-' + IntToStr(R.TokenStop - Base);
        Result := Result + ' ';
      end;
    except
      on E: EJsonError do
        Result := Result + E.Reason + '@' + IntToStr(E.Offset - Base);
    end;
  finally
    R.Free;
  end;
end;

function XmlRun(const T: string; Start, Len: Integer): string;
var
  R: TXmlReader;
begin
  Result := '';
  R := TXmlReader.CreateRange(T, Start, Len);
  try
    try
      while R.Read do
        Result := Result + IntToStr(Ord(R.Token)) + ' ';
    except
      on E: EXmlError do
        Result := Result + 'error';
    end;
  finally
    R.Free;
  end;
end;

procedure Same(const What, A, B: string; Start, Len: Integer);
begin
  if A <> B then
  begin
    Bad := Bad + 1;
    if Bad < 6 then
      writeln(What, ' ', Start, ' ', Len, ': ', A, ' / ', B);
  end;
end;

function Tokens(const S: string): string;
var
  I, N: Integer;
begin
  N := 0;
  for I := 1 to Length(S) do
    if S[I] = ' ' then
      N := N + 1;
  Result := IntToStr(N) + ' tokens';
  if Pos('error', S) > 0 then
    Result := Result + ', error';
end;

var
  A, L: Integer;
  S: string;
begin
  Bad := 0;
  S := JsonRun('xxxx [1, 2, 3]', 5, 2147483647, 5);
  writeln('json rest: ', Tokens(S));
  writeln('xml rest: ', Tokens(XmlRun('xxxx<a>t</a>', 4, 2147483647)));
  S := JsonRun('[1]', 2147483647, 2147483647, 0);
  if Pos('EOF', S) = 1 then
    S := 'error';
  writeln('json past the end: ', Tokens(S));
  writeln('xml past the end: ', Tokens(XmlRun('<a/>', 2147483647, 2147483647)));
  A := 0;
  while A <= Length(JsonText) do
  begin
    for L := 0 to Length(JsonText) - A do
      Same('json', JsonRun(JsonText, A, L, A), JsonRun(Copy(JsonText, A + 1, L), 0, L, 0), A, L);
    Same('json', JsonRun(JsonText, A, 2147483647, A),
         JsonRun(Copy(JsonText, A + 1, Length(JsonText)), 0, 2147483647, 0), A, -1);
    A := A + 1;
  end;
  A := 0;
  while A <= Length(XmlText) do
  begin
    for L := 0 to Length(XmlText) - A do
      Same('xml', XmlRun(XmlText, A, L), XmlRun(Copy(XmlText, A + 1, L), 0, L), A, L);
    A := A + 7;
  end;
  writeln(Bad, ' differ');
end.
