{ A property redeclared in a descendant, with another type: the descendant's
  is found through it, the ancestor's through the ancestor. Default and
  indexed properties and a plain one.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/property-redeclare.expected
}
program propertyredeclare;
{$mode objfpc}{$H+}
uses sysutils;

type
  TBase = class
  private
    FValue: array[0..3] of longint;
    FPlain: longint;
    function Get(i: longint): longint;
    procedure Put(i, v: longint);
  public
    property Items[i: longint]: longint read Get write Put; default;
    property Plain: longint read FPlain write FPlain;
  end;

  TNamed = class(TBase)
  private
    function GetName(i: longint): string;
    function GetPlainText: string;
  public
    property Items[i: longint]: string read GetName; default;
    property Plain: string read GetPlainText;
  end;

function TBase.Get(i: longint): longint;
begin
  Result := FValue[i];
end;

procedure TBase.Put(i, v: longint);
begin
  FValue[i] := v;
end;

function TNamed.GetName(i: longint): string;
begin
  Result := 'item ' + IntToStr(TBase(self).Items[i]);
end;

function TNamed.GetPlainText: string;
begin
  Result := 'plain ' + IntToStr(TBase(self).Plain);
end;

var
  n: TNamed;
  b: TBase;
begin
  n := TNamed.Create;
  b := n;
  b[1] := 41;
  b.Plain := 7;
  writeln(n[1], ', ', n.Items[1], ', ', n.Plain);
  writeln(b[1] + 1, ' ', b.Items[1], ' ', b.Plain + 1);
  n.Free;
end.
