program main;
{$H+}
uses sysutils, people;
var
  P: TPerson;
  T: TTeam;
begin
  P.Name := 'Ada';
  P.Age := 36;
  SetLength(P.Aliases, 1);
  P.Home.City := 'London';
  WriteLn('[', P.Validate, ']');
  P.Name := 'A';
  WriteLn(P.Validate);
  P.Name := 'Ada';
  P.Age := 200;
  WriteLn(P.Validate);
  P.Age := 36;
  P.Balance := 2.5;
  WriteLn(P.Validate);
  P.Balance := 0;
  SetLength(P.Aliases, 0);
  WriteLn(P.Validate);
  SetLength(P.Aliases, 1);
  P.Home.Zip := 'toolong';
  WriteLn(P.Validate);
  P.Home.Zip := '';
  SetLength(P.Others, 2);
  P.Others[0].City := 'Rome';
  WriteLn(P.Validate);
  P.Others[1].City := 'Oslo';
  WriteLn('[', P.Validate, ']');
  try
    P.Age := -1;
    P.EnsureValid;
  except
    on E: Exception do WriteLn(E.Message);
  end;
  T := TTeam.Create;
  WriteLn(T.Validate);
  T.Title := 'core';
  WriteLn(T.Validate);
  T.Lead := TTeam.Create;
  T.Lead.Title := 'inner';
  WriteLn(T.Validate);
end.
