{ virtual async: async methods of classes can be virtual, abstract and
  overridden, and an interface's methods can be async. The call picks the
  override of the object's class, whether it is awaited, spawned or run on
  the pool; arguments are copied as for any async call.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/virtual-async.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/virtual-async.expected
  RUN: %p3 --mode=objfpc -g %s -o %t.g
  RUN: %t.g | diff - %S/virtual-async.expected
}
{$H+}
program virtualasync;

uses sysutils, threading;

type
  TShape = class
    function Describe(const Prefix: string; N: Integer): async string; virtual; abstract;
    function Area: async Integer; virtual;
  end;

  TSquare = class(TShape)
    FSide: Integer;
    constructor Create(Side: Integer);
    function Describe(const Prefix: string; N: Integer): async string; override;
    function Area: async Integer; override;
  end;

  TSlowSquare = class(TSquare)
    function Area: async Integer; override;
  end;

  TCircle = class(TShape)
    function Describe(const Prefix: string; N: Integer): async string; override;
  end;

  TShapes = array of TShape;

  IFetcher = interface
    function Fetch(const Key: string): async string;
  end;

  TFetchers = array of IFetcher;

  TCache = class(TInterfacedObject, IFetcher)
    function Fetch(const Key: string): async string;
  end;

  TRemote = class(TInterfacedObject, IFetcher)
    function Fetch(const Key: string): async string;
  end;

function TShape.Area: async Integer;
begin
  Result := 0;
end;

constructor TSquare.Create(Side: Integer);
begin
  FSide := Side;
end;

function TSquare.Describe(const Prefix: string; N: Integer): async string;
begin
  Result := Prefix + ' square ' + IntToStr(N * FSide);
end;

function TSquare.Area: async Integer;
begin
  Result := FSide * FSide;
end;

function TSlowSquare.Area: async Integer;
begin
  Sleep(3);
  Result := FSide * FSide + 1;
end;

function TCircle.Describe(const Prefix: string; N: Integer): async string;
begin
  Sleep(1);
  Result := Prefix + ' circle ' + IntToStr(N);
end;

function TCache.Fetch(const Key: string): async string;
begin
  Result := 'cached ' + Key;
end;

function TRemote.Fetch(const Key: string): async string;
begin
  Sleep(2);
  Result := 'remote ' + Key;
end;

procedure Show(const Name, Value: string);
begin
  WriteLn(Name, ': ', Value);
end;

function Total(Shapes: TShapes): async Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(Shapes) do
    Result := Result + await Shapes[I].Area;
end;

function Concurrent(A, B: TShape): async Integer;
begin
  scope nil
    var X := spawn A.Area;
    var Y := spawn B.Area;
    Result := await X * 100 + await Y;
  end;
end;

function FetchAll(Fetchers: TFetchers): async string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Fetchers) do
    Result := Result + await Fetchers[I].Fetch('k' + IntToStr(I)) + ';';
end;

var
  Shapes: TShapes;
  S: TShape;
  T: async Integer;
  Cache, Remote: IFetcher;
begin
  Shapes := [TSquare.Create(3), TSlowSquare.Create(4), TCircle.Create, TShape.Create];
  Show('describe', Wait(Shapes[0].Describe('big', 2)));
  Show('slow', Wait(Shapes[1].Describe('slow', 5)));
  Show('circle', Wait(Shapes[2].Describe('round', 7)));
  Show('area', IntToStr(Wait(Shapes[0].Area)) + ' ' + IntToStr(Wait(Shapes[1].Area))
       + ' ' + IntToStr(Wait(Shapes[2].Area)));
  Show('total', IntToStr(Wait(Total(Shapes))));
  Show('concurrent', IntToStr(Wait(Concurrent(Shapes[0], Shapes[1]))));
  T := Pool.Run(Shapes[1].Area);
  Show('pool', IntToStr(Wait(T)));
  S := Shapes[0];
  Show('as base', IntToStr(Wait(S.Area)));
  Cache := TCache.Create;
  Remote := TRemote.Create;
  Show('interface', Wait(Cache.Fetch('a')) + ' ' + Wait(Remote.Fetch('b')));
  Show('fetch all', Wait(FetchAll([Cache, Remote, Cache])));
end.
