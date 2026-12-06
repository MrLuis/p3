program DebugModern;
{$H+}

type
  TNums = array of integer;
  PA = ^TA;
  TA = array of PA;
  PSelf = ^PSelf;

var
  GlobalStr: string;
  GlobalArr: array of integer;
  NamedArr: TNums;
  RecArr: TA;
  SelfPtr: PSelf;

[NoInline]
function Take(const sub: string): longint;
begin
  Take := length(sub);
end;

procedure Work(const src: string);
var
  sliced: string;
begin
  sliced := Copy(src, 2, 3);
  if Take(sliced) + Take(Copy(src, 1, 2)) = 99 then
    writeln('ok');
end;

begin
  GlobalStr := 'hello';
  SetLength(GlobalArr, 2);
  NamedArr := GlobalArr;
  RecArr := nil;
  SelfPtr := nil;
  Work(GlobalStr);
end.
