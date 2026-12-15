program entities;
{ A small game world with the SlotMap of p3's library (unit slotmap).

  Entities live in a TSlotMap and refer to each other by key, not by pointer
  or index. A missile follows the entity it was aimed at: when that dies,
  and even when its slot is given to a new entity, the missile's key finds
  nothing, instead of hitting whatever took the place. }
{$H+}
uses sysutils, slotmap;

type
  TKind = (kShip, kMissile);

  TEntity = record
    Kind: TKind;
    Name: string;
    HP: Integer;
    { of a missile: what it follows }
    Target: TSlotKey;
  end;

  TWorld = specialize TSlotMap<TEntity>;
  { what World.Ref gives: a pointer to the entity inside the map }
  PEntity = specialize TSlotPtr<TEntity>;

function Ship(const Name: string; HP: Integer): TEntity;
begin
  Result.Kind := kShip;
  Result.Name := Name;
  Result.HP := HP;
  Result.Target := SlotKeyNone;
end;

function Missile(Target: TSlotKey): TEntity;
begin
  Result.Kind := kMissile;
  Result.Name := 'missile';
  Result.HP := 1;
  Result.Target := Target;
end;

procedure Show(World: TWorld; const Title: string);
var
  Key: TSlotKey;
  E: TEntity;
begin
  writeln('-- ', Title, ' (', World.Count, ')');
  for Key in World.Keys do
  begin
    E := World[Key];
    write('  ', SlotKeyStr(Key), ' ', E.Name);
    if E.Kind = kShip then
      write(' hp ', E.HP)
    else if World.Contains(E.Target) then
      write(' -> ', World[E.Target].Name)
    else
      write(' -> (target gone)');
    writeln;
  end;
end;

{ The missiles hit what they follow: that loses 5 hp and, at 0 or less, is
  removed at once; each missile is spent. }
procedure Step(World: TWorld);
var
  Key: TSlotKey;
  Target: TSlotKey;
  Hit: PEntity;
begin
  for Key in World.Keys do
    if World.Contains(Key) and (World[Key].Kind = kMissile) then
    begin
      Target := World[Key].Target;
      Hit := World.Ref(Target);
      if Hit <> nil then
      begin
        Hit^.HP := Hit^.HP - 5;
        writeln('  ', Hit^.Name, ' is hit: hp ', Hit^.HP);
        if Hit^.HP <= 0 then
        begin
          writeln('  ', Hit^.Name, ' is destroyed');
          World.Remove(Target);
        end;
      end
      else
        writeln('  a missile finds no target');
      World.Remove(Key);
    end;
end;

var
  World: TWorld;
  Hero, Scout, Old, Key: TSlotKey;
  I: Integer;
begin
  World := TWorld.Create;
  Hero := World.Insert(Ship('hero', 20));
  Scout := World.Insert(Ship('scout', 5));
  World.Insert(Missile(Scout));
  World.Insert(Missile(Scout));
  Show(World, 'launch');

  { the first missile destroys the scout; the second has nothing to hit }
  Step(World);
  Show(World, 'after the hits');

  { a wave of ships takes the free slots, the scout's among them (the last
    one freed is the first one taken): its old key is not valid for the ship
    that has the slot now }
  Old := Scout;
  for I := 1 to 3 do
  begin
    Key := World.Insert(Ship('wave' + IntToStr(I), 40));
    writeln('  ', World[Key].Name, ' has key ', SlotKeyStr(Key));
  end;
  writeln('  the old scout had key ', SlotKeyStr(Old));
  World.Insert(Missile(Old));
  Step(World);
  Show(World, 'the wave is safe from the stale key');

  writeln('hero alive: ', World.Contains(Hero), ', old scout alive: ', World.Contains(Old));
  World.Free;
end.
