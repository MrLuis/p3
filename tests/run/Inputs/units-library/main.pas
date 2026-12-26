program unitslibrary;
uses classes;
var
  L: TStringList;
begin
  L := TStringList.Create;
  L.Add('b');
  L.Add('a');
  L.Sort;
  writeln(L.Count, ' ', L[0]);
  L.Free;
end.
