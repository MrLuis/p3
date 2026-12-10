generator ReportGenerator for Report;
{ Report: calls Describe, which the Describe generator wrote before this
  one (generator chaining); an error when it did not. }
uses p3gen;

procedure Generate(const T: TTypeModel; W: TSourceWriter);
var
  G: TGeneratedMember;
begin
  G := T.FindGenerated('Describe');
  if G = nil then
  begin
    W.Error(T, 'no generator before this one declared Describe for ' + T.Name);
    Exit;
  end;
  W.Member('function Report: string;');
  W.Line('function ' + T.Name + '.Report: string;');
  W.Line('begin');
  W.Line('  Result := ''report from ' + G.Generator + ' (' + G.Kind + ' ' + G.Name +
         ')''#10 + Describe;');
  W.Line('end;');
end;

begin
  RunGenerator(@Generate);
end.
