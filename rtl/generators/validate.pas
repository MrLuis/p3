{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
generator ValidateGenerator for Validate;
{ Validation for unit sysutils's users: for each record or class marked
  [Validate], a function that checks its fields against the attributes on
  them, and a procedure that raises. Use it with  --generator=validate  or,
  in p3.json,  "generators": ["validate"] ; the unit declaring the types
  uses sysutils and declares them `partial`.

    function Validate: string;     (empty when valid, else the first
                                    problem, as 'Field: message')
    procedure EnsureValid;         (raises Exception with that text)

  Attributes on fields (the type decides what applies, as the model of
  p3gen resolves it; a misplaced one is an error at the field):

    [Required]            a string that is not empty, an array that has
                          elements, a class reference that is not nil
    [Range(Min, Max)]     a number within the bounds
    [MinLength(N)]        a string or an array of at least N
    [MaxLength(N)]        a string or an array of at most N
    [Skip]                not checked

  A field whose type is itself a [Validate] record or class (or an array
  of them) is checked too, its problems named 'Field.Inner: ...'. }
uses p3gen, sysutils;

function Quoted(const S: string): string;
begin
  Result := '''' + StringReplace(S, '''', '''''', [rfReplaceAll]) + '''';
end;

{ a line of the function being written }
procedure Put(W: TSourceWriter; const S: string);
begin
  W.Line('  ' + S);
end;

function Countable(R: TResolvedType): Boolean;
begin
  Result := (R.Kind = 'string') or (R.Kind = 'dynarray');
end;

procedure CheckField(W: TSourceWriter; F: TFieldModel);
var
  R: TResolvedType;
  A: TAttributeModel;
  E: TResolvedType;
begin
  R := F.Resolved;
  if F.HasAttribute('Required') then
  begin
    if R.Kind = 'string' then
      Put(W, 'if ' + F.Name + ' = '''' then Exit(' + Quoted(F.Name + ': is required') + ');')
    else if R.Kind = 'dynarray' then
      Put(W, 'if Length(' + F.Name + ') = 0 then Exit(' + Quoted(F.Name + ': is required') + ');')
    else if R.Kind = 'class' then
      Put(W, 'if ' + F.Name + ' = nil then Exit(' + Quoted(F.Name + ': is required') + ');')
    else
      W.Error(F, '[Required] needs a string, an array or a class, not ' +
              F.TypeName + ' (' + R.Kind + ')');
  end;
  A := F.FindAttribute('Range');
  if A <> nil then
  begin
    if not R.IsNumeric then
      W.Error(F, '[Range] needs a number, not ' + F.TypeName + ' (' + R.Kind + ')')
    else if A.ArgCount <> 2 then
      W.Error(F, '[Range] takes a minimum and a maximum')
    else
      Put(W, 'if (' + F.Name + ' < ' + A.Text(0) + ') or (' + F.Name + ' > ' +
          A.Text(1) + ') then Exit(' +
          Quoted(F.Name + ': must be between ' + A.Text(0) + ' and ' + A.Text(1)) + ');');
  end;
  A := F.FindAttribute('MinLength');
  if A <> nil then
  begin
    if not Countable(R) then
      W.Error(F, '[MinLength] needs a string or an array, not ' + F.TypeName +
              ' (' + R.Kind + ')')
    else if A.ArgCount <> 1 then
      W.Error(F, '[MinLength] takes a length')
    else
      Put(W, 'if Length(' + F.Name + ') < ' + A.Text(0) + ' then Exit(' +
          Quoted(F.Name + ': must have at least ' + A.Text(0)) + ');');
  end;
  A := F.FindAttribute('MaxLength');
  if A <> nil then
  begin
    if not Countable(R) then
      W.Error(F, '[MaxLength] needs a string or an array, not ' + F.TypeName +
              ' (' + R.Kind + ')')
    else if A.ArgCount <> 1 then
      W.Error(F, '[MaxLength] takes a length')
    else
      Put(W, 'if Length(' + F.Name + ') > ' + A.Text(0) + ' then Exit(' +
          Quoted(F.Name + ': must have at most ' + A.Text(0)) + ');');
  end;
  // a field that is a [Validate] type, or an array of them
  if R.HasAttribute('Validate') and ((R.Kind = 'record') or (R.Kind = 'class')) then
  begin
    if R.Kind = 'class' then
      Put(W, 'if ' + F.Name + ' <> nil then');
    Put(W, 'begin');
    Put(W, '  Msg := ' + F.Name + '.Validate;');
    Put(W, '  if Msg <> '''' then Exit(' + Quoted(F.Name + '.') + ' + Msg);');
    Put(W, 'end;');
  end
  else if (R.Kind = 'dynarray') and (R.Element <> nil) then
  begin
    E := R.Element;
    if E.HasAttribute('Validate') and ((E.Kind = 'record') or (E.Kind = 'class')) then
    begin
      Put(W, 'for I := 0 to High(' + F.Name + ') do');
      if E.Kind = 'class' then
        Put(W, '  if ' + F.Name + '[I] <> nil then');
      Put(W, '  begin');
      Put(W, '    Msg := ' + F.Name + '[I].Validate;');
      Put(W, '    if Msg <> '''' then Exit(' + Quoted(F.Name + '[') +
          ' + IntToStr(I) + ' + Quoted('].') + ' + Msg);');
      Put(W, '  end;');
    end;
  end;
end;

procedure Generate(const T: TTypeModel; W: TSourceWriter);
var
  I: Integer;
begin
  if T.Kind = 'enum' then
  begin
    W.Error(T, '[Validate] is for records and classes, not enumerations');
    Exit;
  end;
  W.Member('function Validate: string;');
  W.Member('procedure EnsureValid;');
  W.Line('function ' + T.Name + '.Validate: string;');
  W.Line('var');
  W.Line('  Msg: string;');
  W.Line('  I: Integer;');
  W.Line('begin');
  Put(W, 'Msg := '''';');
  Put(W, 'I := 0;');
  for I := 0 to Length(T.Fields) - 1 do
    if not T.Fields[I].HasAttribute('Skip') then
      CheckField(W, T.Fields[I]);
  Put(W, 'Result := '''';');
  W.Line('end;');
  W.Line('procedure ' + T.Name + '.EnsureValid;');
  W.Line('var');
  W.Line('  Msg: string;');
  W.Line('begin');
  Put(W, 'Msg := Validate;');
  Put(W, 'if Msg <> '''' then');
  Put(W, '  raise Exception.Create(' + Quoted(T.Name + ' is not valid: ') + ' + Msg);');
  W.Line('end;');
end;

begin
  RunGenerator(@Generate);
end.
