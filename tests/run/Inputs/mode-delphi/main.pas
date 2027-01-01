{ What $mode delphi turns on. Free Pascal 3.2.2 prints the same lines, but for
  the two that need p3 (the compiletime one and the generic one). }
program main;

{$I proj.inc}

uses points;

type
  TColor = (red, green);
  TInts = array of longint;
  TColorHelper = record helper for TColor
    function Name: string;
  end;
  TIntsHelper = record helper for TInts
    function Count: longint;
  end;
  TStrHelper = record helper for string
    function Loud: string;
  end;
  TPointHelper = record helper for TPoint
    procedure Show;
  end;

function TColorHelper.Name: string;
begin
  if Self = red then Result := 'red' else Result := 'green';
end;

function TIntsHelper.Count: longint;
begin
  Result := Length(Self);
end;

function TStrHelper.Loud: string;
begin
  Result := Self + '!';
end;

procedure TPointHelper.Show;
begin
  writeln('point ', X, ' ', Scaled);
end;

var
  p: TPoint;
  i: longint;
  c: TColor;
  a: TInts;
  s: string;

{$ifdef P3}
{ the program that computes it has this file's mode, too }
function LongLength: longint; compiletime;
var
  t: string;
  k: longint;
begin
  t := '';
  for k := 1 to 300 do
    t := t + 'x';
  Result := Length(t);
end;

const
  Long = LongLength();

generic function Show<T>(const x: T): string;
begin
  Result := 'generic'.Loud;
end;
{$endif}

begin
  p := TPoint.Create(2) + TPoint.Create(3);
  p.Show;
  i := 21;
  writeln(i.Twice);
  c := green;
  writeln(c.Name);
  SetLength(a, 4);
  writeln(a.Count);
  s := '';
  for i := 1 to 300 do
    s := s + 'y';
  writeln(Length(s), ' ', 'abc'.Loud);
  Title := s;
  writeln(Length(Title));
  {$ifopt H+} writeln('H+'); {$endif}
  {$ifdef P3}
  writeln(Long, ' ', specialize Show<longint>(1));
  {$endif}
end.
