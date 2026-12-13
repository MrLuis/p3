{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Contnrs: TObjectList with Free Pascal's names and results.
  Needs --mode=objfpc. }
unit contnrs;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses contnrs_needs_mode_objfpc;
{$ELSE}

uses classes;

type
  { A TList of objects. One that owns them (the default) frees each object
    that leaves the list, except through Extract; as in Free Pascal, that
    includes an object assigned over itself (L[i] := L[i]). }
  TObjectList = class(TList)
  private
    FOwnsObjects: boolean;
    function GetItem(Index: longint): TObject;
    procedure SetItem(Index: longint; AObject: TObject);
  protected
    procedure Notify(Ptr: pointer; Action: TListNotification); override;
  public
    constructor Create;
    constructor Create(AOwnsObjects: boolean);
    function Extract(Item: TObject): TObject;
    function First: TObject;
    function Last: TObject;
    { The first index from AStartAt of an instance of AClass (exactly, or
      of a descendant too), or -1. }
    function FindInstanceOf(AClass: TClass; AExact: boolean = true;
      AStartAt: longint = 0): longint;
    property OwnsObjects: boolean read FOwnsObjects write FOwnsObjects;
    property Items[Index: longint]: TObject read GetItem write SetItem; default;
  end;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

constructor TObjectList.Create;
begin
  FOwnsObjects := true;
end;

constructor TObjectList.Create(AOwnsObjects: boolean);
begin
  FOwnsObjects := AOwnsObjects;
end;

procedure TObjectList.Notify(Ptr: pointer; Action: TListNotification);
begin
  unsafe
    if FOwnsObjects and (Action = lnDeleted) then
      TObject(Ptr).Free;
  end;
  inherited Notify(Ptr, Action);
end;

function TObjectList.GetItem(Index: longint): TObject;
begin
  unsafe
  Result := TObject(TList(self).Items[Index]);
end;
end;

procedure TObjectList.SetItem(Index: longint; AObject: TObject);
begin
  unsafe
  TList(self).Items[Index] := pointer(AObject);
end;
end;

function TObjectList.Extract(Item: TObject): TObject;
begin
  unsafe
  Result := TObject(inherited Extract(pointer(Item)));
end;
end;

function TObjectList.First: TObject;
begin
  unsafe
  Result := TObject(inherited First);
end;
end;

function TObjectList.Last: TObject;
begin
  unsafe
  Result := TObject(inherited Last);
end;
end;

function TObjectList.FindInstanceOf(AClass: TClass; AExact: boolean;
  AStartAt: longint): longint;
var
  i: longint;
  o: TObject;
begin
  i := AStartAt;
  if i < 0 then
    i := 0;
  while i < Count do
  begin
    o := GetItem(i);
    if o <> nil then
      if (AExact and (o.ClassType = AClass)) or
         ((not AExact) and o.InheritsFrom(AClass)) then
        exit(i);
    i := i + 1;
  end;
  Result := -1;
end;

{$ENDIF}

end.
