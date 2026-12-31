{ What the cafe's programs share. }
unit cafetools;

{$H+}

interface

uses sysutils, netasync;

{ a line of the log, written at once }
procedure Say(const Text: string);
{ listens on 127.0.0.1 (0: any free port), says so, or ends the program }
function ListenOn(const Name: string; Port: Integer): TSocket;
{ '127.0.0.1:50051' in its parts; False if it is not like that }
function SplitHostPort(const S: string; out Host: string; out Port: Integer): Boolean;

implementation

procedure Say(const Text: string);
begin
  Writeln(Text);
  Flush(Output);
end;

function ListenOn(const Name: string; Port: Integer): TSocket;
begin
  try
    Result := NetListen(Port, 128, false);
  except
    on E: ENetError do
    begin
      Say(`${Name}: cannot listen on port ${IntToStr(Port)} (${E.Message})`);
      Halt(1);
    end;
  end;
  Say(`${Name} on port ${IntToStr(NetBoundPort(Result))}`);
end;

function SplitHostPort(const S: string; out Host: string; out Port: Integer): Boolean;
var
  colon: Integer;
begin
  colon := Pos(':', S);
  Host := Copy(S, 1, colon - 1);
  Port := StrToIntDef(Copy(S, colon + 1, Length(S)), 0);
  Result := (colon > 1) and (Port > 0) and (Port < 65536);
end;

end.
