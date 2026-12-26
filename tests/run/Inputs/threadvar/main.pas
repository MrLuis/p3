program main;
uses state;
{$ifdef windows}
type
  TStart = function(Arg: pointer): longword; cdecl; { (Win64 has one convention) }
function CreateThread(Attr: pointer; Stack: PtrUInt; Start: TStart; Arg: pointer;
  Flags: longword; Id: pointer): pointer; stdcall; external 'kernel32' name 'CreateThread';
function WaitForSingleObject(H: pointer; Ms: longword): longword; stdcall;
  external 'kernel32' name 'WaitForSingleObject';
{$else}
type
  TStart = function(Arg: pointer): pointer; cdecl;
function pthread_create(var Id: pointer; Attr: pointer; Start: TStart;
  Arg: pointer): longint; cdecl; external 'c' name 'pthread_create';
function pthread_join(Id: pointer; Ret: pointer): longint; cdecl;
  external 'c' name 'pthread_join';
{$endif}
threadvar
  Mine: integer;
var
  threadvar: integer; { (not a reserved word) }
  P: ^integer;

procedure Work;
begin
  writeln('thread ', Mine, Depth, '[', Name, ']', Where.X, ' ', Next, ' ', Next);
  Mine := 5;
  Depth := 6;
  Name := 'other';
  Where.X := 7;
  writeln('thread ', Mine, Depth, '[', Name, ']', Where.X, ' ', P^);
  Name := '';
  Total := Total + 1;
end;

{$ifdef windows}
function Run(Arg: pointer): longword; cdecl;
begin
  Work;
  Result := 0;
end;
procedure Start;
begin
  WaitForSingleObject(CreateThread(nil, 0, @Run, nil, 0, nil), $FFFFFFFF);
end;
{$else}
function Run(Arg: pointer): pointer; cdecl;
begin
  Work;
  Result := nil;
end;
procedure Start;
var
  Id: pointer;
begin
  if pthread_create(Id, nil, @Run, nil) = 0 then
    pthread_join(Id, nil);
end;
{$endif}

begin
  threadvar := 1;
  Mine := 10;
  P := @Mine;
  Depth := 20;
  Name := 'main';
  Where.X := 30;
  writeln(Next, ' ', Next, ' ', Next);
  Start;
  Start;
  writeln('main ', Mine, ' ', Depth, ' ', Name, ' ', Where.X, ' ', Next, ' ', Total + threadvar);
end.
