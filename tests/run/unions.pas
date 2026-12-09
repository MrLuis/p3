{ Sum types (objfpc): a union has variants with payloads of their own; its
  values are built by naming a variant (Circle(2.0), Point), and taken apart
  by `case`, whose patterns bind the payload (Circle(r)), may have a `when`
  guard, and must handle every variant unless there is an else part. A
  generic union is built from the type wanted.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/unions.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/unions.expected
  RUN: %p3 --mode=objfpc -g %s -o %t.dbg
  RUN: %t.dbg | diff - %S/unions.expected
}
program unions;

uses sysutils;

type
  TShape = union
    Circle(Radius: Double);
    Rect(W, H: Double);
    Named(Name: string; Sides: integer);
    Point;
  end;

  generic TResult<T, E> = union
    Ok(Value: T);
    Err(Error: E);
  end;
  TParse = specialize TResult<integer, string>;

  TToken = union
    Num(Value: integer);
    Word(Text: string);
    Eof;
  end;

  TBox = record
    Id: integer;
    Shape: TShape;
  end;

function Area(const S: TShape): Double;
begin
  Result := case S of
    Circle(r) when r > 0: 3.0 * r * r;
    Circle(_):            0.0;
    Rect(w, h):           w * h;
    Named(_, n):          n;
    Point:                0.0;
  end;
end;

function Describe(const S: TShape): string;
begin
  case S of
    Circle(r): Result := 'circle ' + FloatToStr(r);
    Named(nm, n): Result := nm + '/' + IntToStr(n);
    Rect, Point: Result := 'plain';
  end;
end;

function Kind(const S: TShape): string;
begin
  case S of
    Point: Result := 'point';
    else Result := 'shape';
  end;
end;

function Parse(const S: string): TParse;
var
  N: integer;
begin
  if TryStrToInt(S, N) then
    Result := Ok(N)
  else
    Result := Err('bad number: ' + S);
end;

function Show(const R: TParse): string;
begin
  Result := case R of
    Ok(v): 'ok ' + IntToStr(v);
    Err(e): 'error ' + e;
  end;
end;

function Early(const S: string): TParse;
begin
  if S = '' then
    exit(Err('empty'));
  Result := Parse(S);
end;

var
  S, T: TShape;
  Shapes: array[1..4] of TShape;
  Box: TBox;
  Tok: TToken;
  I, Total: integer;
  Words: string;
begin
  S := Circle(2.0);
  writeln(Area(S):0:1);
  S := Rect(3, 4);
  writeln(Area(S):0:1);
  writeln(Area(Circle(-1.0)):0:1, ' ', Area(Named('tri', 3)):0:1, ' ',
          Area(Point):0:1);
  writeln(Describe(Circle(1.5)), ' ', Describe(Named('sq', 4)), ' ',
          Describe(Point), ' ', Describe(Rect(1, 1)));
  writeln(Kind(Point), ' ', Kind(Circle(1)));

  { a copy owns its payload }
  S := Named('first', 1);
  T := S;
  S := Named('second', 2);
  writeln(Describe(T), ' ', Describe(S));

  { arrays and records of unions }
  Shapes[1] := Circle(1);
  Shapes[2] := Rect(2, 3);
  Shapes[3] := Named('x', 9);
  Shapes[4] := Point;
  Total := 0;
  for I := 1 to 4 do
    Total := Total + Round(Area(Shapes[I]));
  writeln(Total);
  Box.Id := 7;
  Box.Shape := Named('boxed', 5);
  writeln(Box.Id, ' ', Describe(Box.Shape));

  { generic union }
  writeln(Show(Parse('42')));
  writeln(Show(Parse('x')));
  writeln(Show(Early('')));
  var R: TParse := Ok(7);
  writeln(Show(R));

  { built in a loop: each value is its own }
  Words := '';
  for I := 1 to 3 do
  begin
    if Odd(I) then
      Tok := Num(I * 10)
    else
      Tok := Word('w' + IntToStr(I));
    Words := Words + case Tok of
      Num(n): '[' + IntToStr(n) + ']';
      Word(t): '<' + t + '>';
      Eof: '$';
    end;
  end;
  writeln(Words);
end.
