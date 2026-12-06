program noclass;
type
  TA = class
    procedure Run;
  end;
procedure TMissing.Run;
begin
  inherited Run;
  inherited;
end;
class function TNope.Make: integer;
begin
  Make := undeclared + 1;
end;
procedure TA.Run;
begin
end;
begin
end.
