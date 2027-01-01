program Acme.Demo;
uses
  SysUtils, Acme, Acme . Tools, ACME.TOOLS.TEXT, Acme.TKit, Gauge.Net, Meters;
type
  TChild = class(Acme.Tools.TBase)
    function Who: string; override;
  end;
  TIntBox = specialize TBox<longint>;
  TFn = reference to function: longint;
  TLocal = record
    Tools: record
      Count: longint;
    end;
  end;
function TChild.Who: string;
begin
  Who := 'child of ' + inherited Who;
end;
procedure Hidden;
var
  Acme: TLocal; { the program's own name hides the units }
begin
  Acme.Tools.Count := 77;
  writeln('hidden: ', Acme.Tools.Count);
end;
procedure Run(F: TFn);
begin
  writeln('lambda: ', F());
end;
var
  B: TIntBox;
  C: Acme.Tools.TBase;
  K: TKit;
  S: longint;
  Shade: Acme.Tools.TShade;
begin
  writeln(Acme.Name, ', ', Acme.Tools.Name, ', ', Acme.Tools.Text.Back);
  writeln('count ', Acme.Tools.Count, ' ', Acme . { a comment } Tools . Count);
  { unit Acme's variable Levels: no unit Acme.Levels }
  Acme.Levels.High := 3;
  writeln('levels ', Acme.Levels.High, ' ', Levels.Low);
  { a variable of another unit named as the start of unit Gauge.Net }
  Gauge.Level := 4;
  writeln('gauge ', Gauge.Level, ' ', Gauge.Net.Speed);
  B := TIntBox.Create;
  writeln(B.Show);
  B.Free;
  writeln(specialize Twice<longint>(21), ' ', System.Acme.Tools.Count);
  C := TChild.Create;
  writeln(C.Who);
  C.Free;
  Acme.TKit.Go; { the routine: the unit's name is the longer one }
  K := TKit.Create;
  K.Go;
  K.Free;
  S := Acme.Tools.Hi;
  Shade := Acme.Tools.Light;
  case S of
    Acme.Tools.Lo: writeln('low');
    Acme.Tools.Hi: writeln('high ', ord(Shade));
  end;
  Run(function[=]: longint => Acme.Tools.Count + S);
  try
    raise Acme.Tools.EOops.Create('oops');
  except
    on E: Acme.Tools.EOops do
      writeln('caught ', E.Message);
  end;
  Hidden;
end.
