{ A function names what its result views (views), so a call can pass a
  temporary for a parameter that is not listed and keep the result.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/span-views.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/span-views.expected
  RUN: %p3 --mode=objfpc --safe=verified %s -o %t.v
  RUN: %t.v | diff - %S/span-views.expected
}
program spanviews;
{$H+}

type
  TBox = class
    Text: string;
    function Head: specialize TReadOnlySpan<Char>; views Self;
  end;

function TBox.Head: specialize TReadOnlySpan<Char>;
begin
  Result := Text[1..3];
end;

{ the result views Line; Sep is only read }
function Field(const Line, Sep: string): specialize TReadOnlySpan<Char>; views Line;
var
  I: Integer;
begin
  I := Pos(Sep, Line);
  if I = 0 then
    I := Length(Line) + 1;
  Result := Line[1..I - 1];
end;

function Copied(const S: specialize TReadOnlySpan<Char>): specialize TReadOnlySpan<Char>;
var
  T: specialize TReadOnlySpan<Char>;
begin
  T := S;
  Result := T;
end;

procedure Show(const K: specialize TReadOnlySpan<Char>);
var
  I: Integer;
begin
  for I := 0 to Length(K) - 1 do
    Write(K[I]);
  WriteLn;
end;

procedure Run;
var
  Line: string;
  K: specialize TReadOnlySpan<Char>;
  B: TBox;
begin
  Line := 'name=value';
  K := Field(Line, '=' + '');       // a temporary for Sep, kept
  Show(K);
  K := Copied(Field(Line, Copy('=x', 1, 1)));
  Show(K);
  B := TBox.Create;
  B.Text := 'abcdef';
  K := B.Head;
  Show(K);
  B.Free;
end;

begin
  Run;
end.
