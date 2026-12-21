program edge;
{$modeswitch typehelpers}
type
  TLine = class(TObject);
  generic TBag<T> where T: class = class
    procedure Add(Item: T);
    procedure Clear;
  end;
  TIntHelp = type helper for longint
    function Twice: longint;
    function Half: longint;
  end;
  TWin = class
    procedure Open;
    procedure Close;
  end;

procedure TBag.Add(Item: T);
begin
end;

function TIntHelp.Twice: longint;
var
  p: ^longint;
begin
  p := @Self;
  unsafe
    Result := p^ * 2;
  end;
end;

procedure TWin.Open;
{$IFDEF WINDOWS}
begin
  writeln('win');
end;
{$ELSE}
var
  s: string;
begin
  s := 'posix';
  writeln(s);
end;
{$ENDIF}

begin
  writeln(TLine.ClassName);
end.
