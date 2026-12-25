{ The writers of json and xml do not wrap where they make room: an output past
  maxint is an EIntOverflow (it was no room made, then a write outside the
  buffer). The lengths here are only claimed, so no gigabytes are needed: the
  room is asked for before a byte is read. Growth itself is compared with
  strings built the plain way.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | FileCheck %s
  CHECK: raw: EIntOverflow, kept [123]
  CHECK: escape to a string: EIntOverflow
  CHECK: xml escape: EIntOverflow
  CHECK: 0 differ
}
{$H+}
program writerlengths;

uses sysutils, json, xml;

var
  Bad: Integer;

procedure Same(const What, Got, Want: string);
begin
  if Got <> Want then
  begin
    Inc(Bad);
    writeln(What, ' differs: ', Length(Got), ' for ', Length(Want));
  end;
end;

procedure JsonRaw;
var
  W: TJsonWriter;
  S, R: string;
begin
  W := TJsonWriter.Create(False);
  W.BeginArray;
  W.Value(123);
  S := 'abc';
  R := 'written';
  try
    unsafe
      W.RawChars(PChar(S), MaxInt);
    end;
  except
    on E: Exception do
      R := E.ClassName;
  end;
  W.EndArray;
  writeln('raw: ', R, ', kept ', W.Text);
  W.Free;
end;

procedure EscapeToString;
var
  B, R: string;
  Len: Integer;
begin
  B := 'abc';
  Len := MaxInt - 2;
  R := 'written';
  try
    JsonEscapeTo(B, Len, 'hello');
  except
    on E: Exception do
      R := E.ClassName;
  end;
  writeln('escape to a string: ', R);
end;

procedure XmlEscaped;
var
  B: TXmlCharBuf;
  R: string;
  Len: Integer;
begin
  SetLength(B, 3);
  Len := MaxInt - 2;
  R := 'written';
  try
    XmlEscapeTo(B, Len, 'hello', False);
  except
    on E: Exception do
      R := E.ClassName;
  end;
  writeln('xml escape: ', R);
end;

{ every length around the sizes the buffers grow at, whole and in pieces }
procedure Growth;
var
  N, I: Integer;
  S, Want, Buf: string;
  J: TJsonWriter;
  X: TXmlWriter;
  Len: Integer;
begin
  S := '';
  for N := 0 to 700 do
  begin
    Same('quote', JsonQuote(S), '"' + S + '"');
    Same('escape', XmlEscape(S, True), S);
    Buf := '';
    Len := 0;
    JsonEscapeTo(Buf, Len, S);
    JsonEscapeTo(Buf, Len, '"');
    JsonEscapeTo(Buf, Len, S);
    Same('escape to', Copy(Buf, 1, Len), S + '\"' + S);
    J := TJsonWriter.Create(N mod 2 = 1);
    J.BeginArray;
    J.Value(S);
    J.Value(7);
    J.EndArray;
    if N mod 2 = 1 then
      Want := '['#10'  "' + S + '",'#10'  7'#10']'
    else
      Want := '["' + S + '",7]';
    Same('json', J.Text, Want);
    J.Free;
    X := TXmlWriter.Create(False);
    X.StartElement('r');
    X.Raw(S);
    X.Raw(S);
    X.EndElement;
    Same('xml', X.AsXml, '<r>' + S + S + '</r>');
    X.Free;
    S := S + Chr(Ord('a') + N mod 26);
  end;
  { one character at a time, and all of them to escape }
  S := '';
  Want := '';
  for I := 1 to 5000 do
  begin
    S := S + #10;
    Want := Want + '\n';
  end;
  Same('all escaped', JsonQuote(S), '"' + Want + '"');
end;

begin
  JsonRaw;
  EscapeToString;
  XmlEscaped;
  Growth;
  writeln(Bad, ' differ');
end.
