generator DescribeGenerator for Describe;
{ Describe: each field with what its type resolves to. }
uses p3gen;

function About(R: TResolvedType): string;
begin
  Result := R.Kind + ' ' + R.Name;
  if R.Element <> nil then
    Result := Result + ' of (' + About(R.Element) + ')';
  if R.HasAttribute('Plain') then
    Result := Result + ' [Plain]';
end;

procedure Generate(const T: TTypeModel; W: TSourceWriter);
var
  I: Integer;
begin
  W.Member('function Describe: string;');
  W.Line('function ' + T.Name + '.Describe: string;');
  W.Line('begin');
  W.Line('  Result := '''';');
  for I := 0 to Length(T.Fields) - 1 do
    W.Line('  Result := Result + ''' + T.Fields[I].Name + ': ' +
           About(T.Fields[I].Resolved) + '''#10;');
  W.Line('end;');
end;

begin
  RunGenerator(@Generate);
end.
