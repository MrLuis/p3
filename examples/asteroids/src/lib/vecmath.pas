{ The few vector routines of the game (raylib's raymath is inline C and not
  part of the binding): 2D vectors as raylib's TVector2, angles in radians. }
unit vecmath;

{$H+}

interface

uses raylib;

const
  Pi = 3.14159265358979;

function V2(X, Y: Single): TVector2;
function Add(const A, B: TVector2): TVector2;
function Sub(const A, B: TVector2): TVector2;
function Scale(const A: TVector2; K: Single): TVector2;
function Len(const A: TVector2): Single;
{ The vector of length L at angle Angle (0: to the right, y grows down). }
function FromAngle(Angle, L: Single): TVector2;
function Rotate(const A: TVector2; Angle: Single): TVector2;
{ The angle of A. }
function AngleOf(const A: TVector2): Single;
{ The angle from From to To as a turn within -Pi..Pi. }
function AngleDiff(From, To_: Single): Single;
{ P put back inside 0..W x 0..H, going out one side coming in the other. }
function Wrap(const P: TVector2; W, H: Single): TVector2;
{ A random Single in Lo..Hi, from raylib's generator (SetRandomSeed). }
function RandomRange(Lo, Hi: Single): Single;

implementation

uses math;

function V2(X, Y: Single): TVector2;
begin
  Result.x := X;
  Result.y := Y;
end;

function Add(const A, B: TVector2): TVector2;
begin
  Result.x := A.x + B.x;
  Result.y := A.y + B.y;
end;

function Sub(const A, B: TVector2): TVector2;
begin
  Result.x := A.x - B.x;
  Result.y := A.y - B.y;
end;

function Scale(const A: TVector2; K: Single): TVector2;
begin
  Result.x := A.x * K;
  Result.y := A.y * K;
end;

function Len(const A: TVector2): Single;
begin
  Result := Hypot(A.x, A.y);
end;

function FromAngle(Angle, L: Single): TVector2;
begin
  Result.x := Cos(Angle) * L;
  Result.y := Sin(Angle) * L;
end;

function Rotate(const A: TVector2; Angle: Single): TVector2;
begin
  Result.x := A.x * Cos(Angle) - A.y * Sin(Angle);
  Result.y := A.x * Sin(Angle) + A.y * Cos(Angle);
end;

function AngleOf(const A: TVector2): Single;
begin
  Result := ArcTan2(A.y, A.x);
end;

function AngleDiff(From, To_: Single): Single;
begin
  Result := To_ - From;
  while Result > Pi do
    Result := Result - 2 * Pi;
  while Result < -Pi do
    Result := Result + 2 * Pi;
end;

function Wrap(const P: TVector2; W, H: Single): TVector2;
begin
  Result := P;
  if Result.x < 0 then
    Result.x := Result.x + W
  else if Result.x >= W then
    Result.x := Result.x - W;
  if Result.y < 0 then
    Result.y := Result.y + H
  else if Result.y >= H then
    Result.y := Result.y - H;
end;

function RandomRange(Lo, Hi: Single): Single;
begin
  Result := Lo + (Hi - Lo) * GetRandomValue(0, 10000) / 10000;
end;

end.
