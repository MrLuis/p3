program main;

uses Acme.Kit;

type
  TBlur = class(TGraph.TRender)
    function Name: string; override;
  end;
  TFog = class(Acme.Kit.TGraph.TPass.TStep)
    Next: TGraph.TPass;
  end;
  TSide = class(TShape.TCurve)
    Ends: array[0..1] of TShape.TEdge;
  end;

function TBlur.Name: string;
begin
  Name := 'blur of ' + inherited Name;
end;

var
  p: TGraph.TPass;
begin
  p := TBlur.Create;
  writeln(p.Name);
  p.Free;
end.
