program main;
{$mode objfpc}{$H+}
uses lib;
type
  TItem = record s: string; end;
  PItems = ^TItem;
  TUser = class
    Items: PItems;
    function Plain(const a: string): longint;
    function Hold(const a: string): longint;
    function Method(b: TBox): longint;
  end;
function TUser.Plain(const a: string): longint;
begin
  Plain := Quiet(Items^.s, a);
end;
function TUser.Hold(const a: string): longint;
begin
  Hold := Noisy(Items^.s) + length(a);
end;
function TUser.Method(b: TBox): longint;
begin
  Method := b.Size(Items^.s);
end;
var u: TUser;
begin
  u := TUser.Create;
  writeln(u.Plain('x'), u.Hold('y'), u.Method(TBox.Create));
end.
