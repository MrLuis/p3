program main;
{$H+}
uses sysutils, yaml, config;
var
  C, D: TConfig;
  Text: string;
begin
  C := TConfig.Create;
  C.Title := 'The "shop": open';
  C.Version := '1.10';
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
  Text := C.ToYaml;
  Write(Text);
  D := TConfig.FromYaml(Text);
  WriteLn(D.ToYaml = Text, ' ', D.Parent = nil, ' ', D.Matrix[0][1]);
  { an unquoted scalar into a string field; a null leaves the zero value }
  D := TConfig.FromYaml('Version: 1.10' + #10 + 'Age: ~' + #10);
  WriteLn(D.Version, ' ', D.Age);
  try
    TConfig.FromYaml('Role: Owner');
  except
    on E: EYamlError do WriteLn(E.Message);
  end;
  try
    TConfig.FromYaml('Age: three');
  except
    on E: EYamlError do WriteLn(E.Message);
  end;
end.
