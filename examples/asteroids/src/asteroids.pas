program asteroids;
{ Asteroids, with p3's raylib binding (unit raylib) and slot maps (unit
  slotmap): bullets, asteroids and sparks live in TSlotMaps, so the loops
  go over a copy of their keys while shots, splits and explosions add and
  remove entities, and a key that outlived its entity finds nothing.

    asteroids               play: left/right turn, up thrust, space fire
    asteroids --demo        the autopilot plays (and restarts when it loses)
    --frames N              close after N frames (with --demo: fixed steps)
    --shot FILE             save a screenshot of the last frame
    --seed N                seed of the random numbers }
{$H+}
uses sysutils, raylib, slotmap, vecmath;

const
  ScreenW = 960;
  ScreenH = 640;
  ShipRadius = 12.0;
  TurnSpeed = 4.4;     { radians per second }
  ThrustPower = 280.0; { pixels per second per second }
  Drag = 0.45;         { the speed lost per second, as a fraction }
  MaxSpeed = 380.0;
  BulletSpeed = 600.0;
  BulletLife = 1.0;
  FireDelay = 0.2;
  Invulnerable = 2.0;  { seconds after a respawn }
  Sides = 10;          { of an asteroid }

type
  TBullet = record
    Pos, Vel: TVector2;
    Life: Single;
  end;

  TAsteroid = record
    Pos, Vel: TVector2;
    Radius, Angle, Spin: Single;
    Size: Integer;     { 3 large, 2 medium, 1 small }
    Shape: array[0..Sides - 1] of Single; { each corner's share of Radius }
  end;

  TSpark = record
    Pos, Vel: TVector2;
    Life, MaxLife: Single;
    Tint: TColor;
  end;

  TShip = record
    Pos, Vel: TVector2;
    Angle: Single;
    Cooldown, Shield: Single;
    Thrusting: Boolean;
  end;

  TBullets = specialize TSlotMap<TBullet>;
  TAsteroids = specialize TSlotMap<TAsteroid>;
  TSparks = specialize TSlotMap<TSpark>;
  PBullet = specialize TSlotPtr<TBullet>;
  PAsteroid = specialize TSlotPtr<TAsteroid>;
  PSpark = specialize TSlotPtr<TSpark>;

var
  Bullets: TBullets;
  Rocks: TAsteroids;
  Sparks: TSparks;
  Ship: TShip;
  Score, Lives, Wave: Integer;
  GameOver: Boolean;
  Demo: Boolean;
  MaxFrames, Frame: Integer;
  ShotFile: string;
  Seed: Integer;

{ ---- the world ---- }

function Fire(const Ship: TShip): TBullet;
begin
  Result.Pos := Add(Ship.Pos, FromAngle(Ship.Angle, ShipRadius * 1.3));
  Result.Vel := Add(Ship.Vel, FromAngle(Ship.Angle, BulletSpeed));
  Result.Life := BulletLife;
end;

function MakeAsteroid(const Pos: TVector2; Size: Integer): TAsteroid;
var
  I: Integer;
  Speed: Single;
begin
  Result.Pos := Pos;
  Result.Size := Size;
  case Size of
    3: Result.Radius := 46;
    2: Result.Radius := 28;
  else
    Result.Radius := 15;
  end;
  Speed := RandomRange(30, 60) * (4 - Size);
  Result.Vel := FromAngle(RandomRange(0, 2 * Pi), Speed);
  Result.Angle := RandomRange(0, 2 * Pi);
  Result.Spin := RandomRange(-1.5, 1.5);
  for I := 0 to Sides - 1 do
    Result.Shape[I] := RandomRange(0.7, 1.15);
end;

procedure Burst(const Pos: TVector2; Count: Integer; Tint: TColor; Speed: Single);
var
  I: Integer;
  S: TSpark;
begin
  for I := 1 to Count do
  begin
    S.Pos := Pos;
    S.Vel := FromAngle(RandomRange(0, 2 * Pi), RandomRange(Speed * 0.3, Speed));
    S.MaxLife := RandomRange(0.3, 0.9);
    S.Life := S.MaxLife;
    S.Tint := Tint;
    Sparks.Insert(S);
  end;
end;

procedure SpawnWave;
var
  I: Integer;
  Pos: TVector2;
begin
  Wave := Wave + 1;
  for I := 1 to 3 + Wave do
  begin
    { on a screen edge, not on the ship }
    repeat
      Pos := V2(RandomRange(0, ScreenW), RandomRange(0, ScreenH));
      if GetRandomValue(0, 1) = 0 then
        Pos.x := 0
      else
        Pos.y := 0;
    until Len(Sub(Pos, Ship.Pos)) > 200;
    Rocks.Insert(MakeAsteroid(Pos, 3));
  end;
end;

procedure ResetShip;
begin
  Ship.Pos := V2(ScreenW / 2, ScreenH / 2);
  Ship.Vel := V2(0, 0);
  Ship.Angle := -Pi / 2;
  Ship.Cooldown := 0;
  Ship.Shield := Invulnerable;
  Ship.Thrusting := False;
end;

procedure NewGame;
begin
  Bullets.Clear;
  Rocks.Clear;
  Sparks.Clear;
  Score := 0;
  Lives := 3;
  Wave := 0;
  GameOver := False;
  ResetShip;
  SpawnWave;
end;

{ An asteroid is hit: it splits in two, or goes. }
procedure Shatter(Key: TSlotKey);
var
  A, Half: TAsteroid;
  I: Integer;
begin
  if not Rocks.TryRemove(Key, A) then
    exit;
  Score := Score + (4 - A.Size) * 50;
  Burst(A.Pos, 6 + 4 * A.Size, GRAY, 140);
  if A.Size > 1 then
    for I := 1 to 2 do
    begin
      Half := MakeAsteroid(A.Pos, A.Size - 1);
      Half.Vel := Add(Half.Vel, Scale(A.Vel, 0.5));
      Rocks.Insert(Half);
    end;
end;

{ ---- the autopilot (--demo): shoot the nearest asteroid, keep away from it }

procedure Autopilot(var Turn: Single; var Thrust, Shoot: Boolean);
var
  Key, Best: TSlotKey;
  A: TAsteroid;
  Dist, BestDist, Diff, Aim: Single;
  Rel: TVector2;
begin
  Turn := 0;
  Thrust := False;
  Shoot := False;
  Best := SlotKeyNone;
  BestDist := 1.0e9;
  for Key in Rocks.Keys do
  begin
    A := Rocks[Key];
    Dist := Len(Sub(A.Pos, Ship.Pos)) - A.Radius;
    if Dist < BestDist then
    begin
      BestDist := Dist;
      Best := Key;
    end;
  end;
  if not Rocks.TryGet(Best, A) then
    exit;
  Rel := Sub(A.Pos, Ship.Pos);
  Aim := AngleOf(Rel);
  if BestDist < 90 then
    Aim := Aim + Pi; { too close: turn away and thrust }
  Diff := AngleDiff(Ship.Angle, Aim);
  if Diff > 0.05 then
    Turn := 1
  else if Diff < -0.05 then
    Turn := -1;
  Shoot := (Abs(Diff) < 0.2) and (BestDist < 420);
  Thrust := (BestDist < 90) and (Abs(Diff) < 0.6) and (Len(Ship.Vel) < 220);
end;

{ ---- one step of the game ---- }

procedure Step(Dt: Single);
var
  Turn: Single;
  Thrust, Shoot: Boolean;
  Key, BKey, AKey: TSlotKey;
  B: PBullet;
  A: PAsteroid;
  S: PSpark;
  Speed: Single;
  Hit: Boolean;
begin
  { the ship }
  Turn := 0;
  Thrust := False;
  Shoot := False;
  if not GameOver then
  begin
    if Demo then
      Autopilot(Turn, Thrust, Shoot)
    else
    begin
      if IsKeyDown(KEY_LEFT) then
        Turn := Turn - 1;
      if IsKeyDown(KEY_RIGHT) then
        Turn := Turn + 1;
      Thrust := IsKeyDown(KEY_UP);
      Shoot := IsKeyDown(KEY_SPACE);
    end;
    Ship.Angle := Ship.Angle + Turn * TurnSpeed * Dt;
    Ship.Thrusting := Thrust;
    if Thrust then
    begin
      Ship.Vel := Add(Ship.Vel, FromAngle(Ship.Angle, ThrustPower * Dt));
      Burst(Sub(Ship.Pos, FromAngle(Ship.Angle, ShipRadius)), 1, ORANGE, 90);
    end;
    Ship.Vel := Scale(Ship.Vel, 1 - Drag * Dt);
    Speed := Len(Ship.Vel);
    if Speed > MaxSpeed then
      Ship.Vel := Scale(Ship.Vel, MaxSpeed / Speed);
    Ship.Pos := Wrap(Add(Ship.Pos, Scale(Ship.Vel, Dt)), ScreenW, ScreenH);
    Ship.Cooldown := Ship.Cooldown - Dt;
    Ship.Shield := Ship.Shield - Dt;
    if Shoot and (Ship.Cooldown <= 0) then
    begin
      Bullets.Insert(Fire(Ship));
      Ship.Cooldown := FireDelay;
    end;
  end;

  { bullets, asteroids and sparks move (a copy of the keys: they go) }
  for Key in Bullets.Keys do
  begin
    B := Bullets.Ref(Key);
    B^.Pos := Wrap(Add(B^.Pos, Scale(B^.Vel, Dt)), ScreenW, ScreenH);
    B^.Life := B^.Life - Dt;
    if B^.Life <= 0 then
      Bullets.Remove(Key);
  end;
  for Key in Rocks.Keys do
  begin
    A := Rocks.Ref(Key);
    A^.Pos := Wrap(Add(A^.Pos, Scale(A^.Vel, Dt)), ScreenW, ScreenH);
    A^.Angle := A^.Angle + A^.Spin * Dt;
  end;
  for Key in Sparks.Keys do
  begin
    S := Sparks.Ref(Key);
    S^.Pos := Add(S^.Pos, Scale(S^.Vel, Dt));
    S^.Life := S^.Life - Dt;
    if S^.Life <= 0 then
      Sparks.Remove(Key);
  end;

  { shots against asteroids: both keys are checked again, since an earlier
    hit in this very loop may have taken either away }
  for BKey in Bullets.Keys do
    for AKey in Rocks.Keys do
      if Bullets.Contains(BKey) and Rocks.Contains(AKey) then
        if CheckCollisionCircles(Bullets[BKey].Pos, 3, Rocks[AKey].Pos,
                                 Rocks[AKey].Radius) then
        begin
          Bullets.Remove(BKey);
          Shatter(AKey);
        end;

  { the ship against asteroids }
  if not GameOver and (Ship.Shield <= 0) then
  begin
    Hit := False;
    for AKey in Rocks.Keys do
      if CheckCollisionCircles(Ship.Pos, ShipRadius * 0.8, Rocks[AKey].Pos,
                               Rocks[AKey].Radius * 0.85) then
        Hit := True;
    if Hit then
    begin
      Burst(Ship.Pos, 40, RAYWHITE, 260);
      Lives := Lives - 1;
      if Lives <= 0 then
        GameOver := True
      else
        ResetShip;
    end;
  end;

  if Rocks.Count = 0 then
    SpawnWave;
end;

{ ---- drawing ---- }

procedure DrawShip;
var
  Nose, Left, Right, Tail: TVector2;
begin
  { (blinking while the shield is up) }
  if (Ship.Shield > 0) and (Trunc(Ship.Shield * 10) mod 2 = 0) then
    exit;
  Nose := Add(Ship.Pos, FromAngle(Ship.Angle, ShipRadius * 1.4));
  Left := Add(Ship.Pos, FromAngle(Ship.Angle + 2.5, ShipRadius));
  Right := Add(Ship.Pos, FromAngle(Ship.Angle - 2.5, ShipRadius));
  Tail := Add(Ship.Pos, FromAngle(Ship.Angle + Pi, ShipRadius * 0.55));
  DrawLineEx(Nose, Left, 2, RAYWHITE);
  DrawLineEx(Left, Tail, 2, RAYWHITE);
  DrawLineEx(Tail, Right, 2, RAYWHITE);
  DrawLineEx(Right, Nose, 2, RAYWHITE);
  if Ship.Thrusting then
    DrawLineEx(Add(Ship.Pos, FromAngle(Ship.Angle + Pi, ShipRadius * 0.7)),
               Add(Ship.Pos, FromAngle(Ship.Angle + Pi, ShipRadius * (1.4 + RandomRange(0, 1)))),
               3, ORANGE);
end;

procedure DrawAsteroid(const A: TAsteroid);
var
  I: Integer;
  P, Q: TVector2;
begin
  for I := 0 to Sides - 1 do
  begin
    P := Add(A.Pos, FromAngle(A.Angle + I * 2 * Pi / Sides, A.Radius * A.Shape[I]));
    Q := Add(A.Pos, FromAngle(A.Angle + (I + 1) * 2 * Pi / Sides,
                              A.Radius * A.Shape[(I + 1) mod Sides]));
    DrawLineEx(P, Q, 2, LIGHTGRAY);
  end;
end;

procedure Draw;
var
  Key: TSlotKey;
  S: TSpark;
  Tint: TColor;
begin
  ClearBackground(BLACK);
  for Key in Sparks.Keys do
  begin
    S := Sparks[Key];
    Tint := Fade(S.Tint, S.Life / S.MaxLife);
    DrawCircleV(S.Pos, 2, Tint);
  end;
  for Key in Rocks.Keys do
    DrawAsteroid(Rocks[Key]);
  for Key in Bullets.Keys do
    DrawCircleV(Bullets[Key].Pos, 2.5, YELLOW);
  if not GameOver then
    DrawShip;
  DrawText(TextFormat('SCORE %06d', Score), 16, 12, 24, RAYWHITE);
  DrawText(TextFormat('WAVE %d', Wave), ScreenW div 2 - 40, 12, 24, RAYWHITE);
  DrawText(TextFormat('LIVES %d', Lives), ScreenW - 130, 12, 24, RAYWHITE);
  if GameOver then
  begin
    DrawText('GAME OVER', ScreenW div 2 - 120, ScreenH div 2 - 40, 48, RED);
    DrawText('press ENTER to play again', ScreenW div 2 - 135, ScreenH div 2 + 20,
             20, GRAY);
  end;
  if Demo then
    DrawText('DEMO', 16, ScreenH - 30, 20, GRAY);
end;

{ ---- the program ---- }

procedure ReadArguments;
var
  I: Integer;
begin
  Seed := 1;
  I := 1;
  while I <= ParamCount do
  begin
    if ParamStr(I) = '--demo' then
      Demo := True
    else if (ParamStr(I) = '--frames') and (I < ParamCount) then
    begin
      I := I + 1;
      MaxFrames := StrToInt(ParamStr(I));
    end
    else if (ParamStr(I) = '--shot') and (I < ParamCount) then
    begin
      I := I + 1;
      ShotFile := ParamStr(I);
    end
    else if (ParamStr(I) = '--seed') and (I < ParamCount) then
    begin
      I := I + 1;
      Seed := StrToInt(ParamStr(I));
    end;
    I := I + 1;
  end;
end;

var
  Dt: Single;
begin
  ReadArguments;
  SetRandomSeed(Seed);
  SetConfigFlags(FLAG_MSAA_4X_HINT or FLAG_VSYNC_HINT);
  InitWindow(ScreenW, ScreenH, 'Asteroids - p3 and raylib');
  SetTargetFPS(60);
  Bullets := TBullets.Create;
  Rocks := TAsteroids.Create;
  Sparks := TSparks.Create;
  NewGame;
  while not WindowShouldClose do
  begin
    if (MaxFrames > 0) and Demo then
      Dt := 1 / 60 { (the same game on every machine) }
    else
      Dt := GetFrameTime;
    if Dt > 0.05 then
      Dt := 0.05;
    Step(Dt);
    if GameOver and (IsKeyPressed(KEY_ENTER) or Demo) then
      NewGame;
    BeginDrawing;
    Draw;
    Frame := Frame + 1;
    EndDrawing;
    { (raylib draws in EndDrawing: the picture is there only after it) }
    if (MaxFrames > 0) and (Frame >= MaxFrames) and (ShotFile <> '') then
      TakeScreenshot(PChar(ShotFile));
    if (MaxFrames > 0) and (Frame >= MaxFrames) then
      break;
  end;
  CloseWindow;
  Bullets.Free;
  Rocks.Free;
  Sparks.Free;
end.
