program main;
{$H+}
uses sysutils, toml, config;
var
  C, D: TConfig;
  Text: string;
begin
  C := TConfig.Create;
  C.Title := 'The "shop"';
  C.Debug := True;
  C.Ratio := 2;
  C.Big := 42;
  C.Age := 36;
  C.Role := TRole.Editor;
  SetLength(C.Roles, 2);
  C.Roles[1] := TRole.Viewer;
  C.Main.Host := 'localhost';
  C.Main.Port := 8080;
  SetLength(C.Mirrors, 1);
  C.Mirrors[0].Host := 'mirror';
  SetLength(C.Matrix, 2);
  SetLength(C.Matrix[0], 2);
  C.Matrix[0][1] := 2;
  Text := C.ToToml;
  Write(Text);
  D := TConfig.FromToml(Text);
  WriteLn(D.ToToml = Text, ' ', D.Parent = nil, ' ', D.Matrix[0][1]);
  try
    TConfig.FromToml('Role = "Owner"');
  except
    on E: ETomlError do WriteLn(E.Message);
  end;
  try
    TConfig.FromToml('Title = 3');
  except
    on E: ETomlError do WriteLn(E.Message);
  end;
end.
