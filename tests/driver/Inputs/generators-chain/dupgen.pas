generator DupGenerator for Describe;
{ Declares what the Describe generator declared too. }
uses p3gen;

procedure Generate(const T: TTypeModel; W: TSourceWriter);
begin
  W.Member('function Describe: string;');
  W.Line('function ' + T.Name + '.Describe: string;');
  W.Line('begin');
  W.Line('  Result := ''dup'';');
  W.Line('end;');
end;

begin
  RunGenerator(@Generate);
end.
