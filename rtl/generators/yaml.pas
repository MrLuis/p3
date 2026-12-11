{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
generator YamlGenerator for Yaml;
{ Typed YAML for unit yaml: for each record, class or enumeration marked
  [Yaml], code that puts it in a TYamlValue mapping and reads it back. Use it
  with  --generator=yaml  or, in p3.json, "generators": ["yaml"]; the unit
  declaring the types uses yaml.

  A record or class T gets

    class procedure YamlWrite(Map: TYamlValue; const V: T); static;
    class function YamlRead(Map: TYamlValue): T; static;
    function ToYaml: AnsiString;
    class function FromYaml(const S: AnsiString): T; static;

  and an enumeration E the functions EToYaml and EFromYaml (its values by
  name).

  Fields: integers, QWord/UInt64 (up to High(Int64)), reals, strings,
  booleans, dynamic arrays of these and of [Yaml] types, and [Yaml] types.
  A class that is nil is written null. [Skip] leaves a field out,
  [YamlName('n')] names it in the YAML. Reading, keys the type does not have
  are ignored, and a missing or null one leaves the field's zero value. A
  string field takes any scalar's text (version: 1.10). Other field types
  are an error at the field. }
uses p3gen, sysutils;

type
  TKind = (tkInt, tkUInt, tkReal, tkString, tkBool, tkArray, tkNamed, tkOther);

var
  { the locals of the routine being written: J0.., N0.. }
  Depth, MaxDepth: Integer;

function Normalize(const S: string): string;
var
  I: Integer;
  Space: Boolean;
begin
  Result := '';
  Space := False;
  for I := 1 to Length(S) do
    if S[I] in [' ', #9, #10, #13] then
      Space := Result <> ''
    else
    begin
      if Space then
        Result := Result + ' ';
      Space := False;
      Result := Result + S[I];
    end;
end;

{ How a field of resolved type R is written (Elem: the elements of an array) }
function KindOf(R: TResolvedType; out Elem: TResolvedType): TKind;
var
  L: string;
  I: Integer;
  Ident: Boolean;
begin
  Elem := nil;
  L := LowerCase(R.Name);
  if R.Kind = 'integer' then
    Exit(tkInt);
  if R.Kind = 'unsigned' then
  begin
    if Pos(',' + L + ',', ',qword,uint64,nativeuint,sizeuint,ptruint,') > 0 then
      Exit(tkUInt);
    Exit(tkInt);
  end;
  if R.Kind = 'float' then
    Exit(tkReal);
  if R.Kind = 'string' then
    Exit(tkString);
  if R.Kind = 'boolean' then
    Exit(tkBool);
  if R.Kind = 'dynarray' then
  begin
    Elem := R.Element;
    Exit(tkArray);
  end;
  if (R.Kind = 'record') or (R.Kind = 'class') or (R.Kind = 'enum') then
  begin
    if R.HasAttribute('Yaml') then
      Exit(tkNamed);
    Exit(tkOther);
  end;
  if R.Kind = 'unknown' then
  begin
    // not declared in the project: a name may have YamlWrite and YamlRead
    // written by hand (or by another generator's unit)
    Ident := L <> '';
    for I := 1 to Length(L) do
      if not (L[I] in ['a'..'z', '0'..'9', '_', '.']) then
        Ident := False;
    if Ident and (Pos(',' + L + ',', ',variant,tobject,') = 0) then
      Exit(tkNamed);
  end;
  Result := tkOther;
end;

{ Can values of type R be written? (the reason in Why if not) }
function Supported(R: TResolvedType; out Why: string): Boolean;
var
  Elem: TResolvedType;
begin
  Why := '';
  case KindOf(R, Elem) of
    tkArray: Result := Supported(Elem, Why);
    tkOther:
      begin
        if (R.Kind = 'record') or (R.Kind = 'class') or (R.Kind = 'enum') then
          Why := 'a field of type ' + R.Name + ', a ' + R.Kind +
                 ' not marked [Yaml], cannot be read or written as YAML; ' +
                 'mark ' + R.Name + ' [Yaml], or the field [Skip]'
        else
          Why := 'a field of type ' + R.Name + ' cannot be read or written ' +
                 'as YAML (only numbers, strings, booleans, dynamic arrays ' +
                 'and [Yaml] types); mark it [Skip]';
        Result := False;
      end;
  else
    Result := True;
  end;
end;

{ a line, unless W is nil (a first pass, counting the locals) }
procedure Put(W: TSourceWriter; const S: string);
begin
  if W <> nil then
    W.Line(S);
end;

procedure NeedLocals;
begin
  Inc(Depth);
  if Depth > MaxDepth then
    MaxDepth := Depth;
end;

{ Name as a Pascal string literal }
function Quoted(const Name: string): string;
begin
  Result := '''' + StringReplace(Name, '''', '''''', [rfReplaceAll]) + '''';
end;

{ lines that put E (of resolved type R) into the table or array Into: with
  the member's name Name (a literal), or at the array's end if Name is '' }
procedure EmitWrite(W: TSourceWriter; R: TResolvedType;
                    const E, Into, Name, Ind: string);
var
  Elem: TResolvedType;
  J, A, Call, NewMap, NewSeq: string;

  function Place(const Value: string): string;
  begin
    if Name = '' then
      Result := Ind + Into + '.Add(' + Value + ');'
    else
      Result := Ind + Into + '.Put(' + Name + ', ' + Value + ');';
  end;

begin
  if Name = '' then
  begin
    NewMap := Into + '.AddMapping';
    NewSeq := Into + '.AddSequence';
  end
  else
  begin
    NewMap := Into + '.PutMapping(' + Name + ')';
    NewSeq := Into + '.PutSequence(' + Name + ')';
  end;
  case KindOf(R, Elem) of
    tkInt: Put(W, Place('Int64(' + E + ')'));
    tkUInt:
      begin
        Put(W, Ind + 'if QWord(' + E + ') > QWord(High(Int64)) then');
        Put(W, Ind + '  YamlError(''an integer too large for YAML'');');
        Put(W, Place('Int64(' + E + ')'));
      end;
    tkReal: Put(W, Place('Double(' + E + ')'));
    tkString: Put(W, Place('AnsiString(' + E + ')'));
    tkBool: Put(W, Place('Boolean(' + E + ')'));
    tkNamed:
      if R.Kind = 'enum' then
        Put(W, Place(Normalize(R.Name) + 'ToYaml(' + E + ')'))
      else
      begin
        Call := Normalize(R.Name) + '.YamlWrite(' + NewMap + ', ' + E + ');';
        if R.Kind <> 'class' then
          Put(W, Ind + Call)
        else
        begin
          Put(W, Ind + 'if ' + E + ' = nil then');
          if Name = '' then
            Put(W, Ind + '  ' + Into + '.AddNull')
          else
            Put(W, Ind + '  ' + Into + '.PutNull(' + Name + ')');
          Put(W, Ind + 'else');
          Put(W, Ind + '  ' + Call);
        end;
      end;
    tkArray:
      begin
        J := 'J' + IntToStr(Depth);
        A := 'A' + IntToStr(Depth);
        NeedLocals;
        Put(W, Ind + A + ' := ' + NewSeq + ';');
        Put(W, Ind + 'for ' + J + ' := 0 to High(' + E + ') do');
        Put(W, Ind + 'begin');
        EmitWrite(W, Elem, E + '[' + J + ']', A, '', Ind + '  ');
        Put(W, Ind + 'end;');
        Dec(Depth);
      end;
  end;
end;

{ lines that read the value Source (a variable) into Target }
procedure EmitRead(W: TSourceWriter; R: TResolvedType;
                   const Source, Target, Ind: string);
var
  Elem: TResolvedType;
  J, V: string;
begin
  case KindOf(R, Elem) of
    tkInt: Put(W, Ind + Target + ' := ' + Source + '.AsInt64;');
    tkUInt:
      begin
        Put(W, Ind + 'if ' + Source + '.AsInt64 < 0 then');
        Put(W, Ind + '  YamlError(''expected an unsigned integer'');');
        Put(W, Ind + Target + ' := ' + Source + '.AsInt64;');
      end;
    tkReal: Put(W, Ind + Target + ' := ' + Source + '.AsDouble;');
    tkString: Put(W, Ind + Target + ' := ' + Source + '.AsText;');
    tkBool: Put(W, Ind + Target + ' := ' + Source + '.AsBoolean;');
    tkNamed:
      if R.Kind = 'enum' then
        Put(W, Ind + Target + ' := ' + Normalize(R.Name) + 'FromYaml(' + Source + ');')
      else
        Put(W, Ind + Target + ' := ' + Normalize(R.Name) + '.YamlRead(' + Source + ');');
    tkArray:
      begin
        J := 'J' + IntToStr(Depth);
        V := 'E' + IntToStr(Depth);
        NeedLocals;
        Put(W, Ind + 'if not ' + Source + '.IsSequence then');
        Put(W, Ind + '  YamlError(''expected a sequence'');');
        Put(W, Ind + 'SetLength(' + Target + ', ' + Source + '.Count);');
        Put(W, Ind + 'for ' + J + ' := 0 to ' + Source + '.Count - 1 do');
        Put(W, Ind + 'begin');
        Put(W, Ind + '  ' + V + ' := ' + Source + '.At(' + J + ');');
        Put(W, Ind + '  if not ' + V + '.IsNull then');
        Put(W, Ind + '  begin');
        EmitRead(W, Elem, V, Target + '[' + J + ']', Ind + '    ');
        Put(W, Ind + '  end;');
        Put(W, Ind + 'end;');
        Dec(Depth);
      end;
  end;
end;

function YamlNameOf(F: TFieldModel): string;
var
  A: TAttributeModel;
begin
  A := F.FindAttribute('YamlName');
  if (A <> nil) and (A.ArgCount > 0) then
    Result := A.Text(0)
  else
    Result := F.Name;
end;

{ the var part of a routine with MaxDepth levels of arrays }
procedure EmitLocals(W: TSourceWriter; const ValuePrefix: string);
var
  I: Integer;
begin
  if MaxDepth = 0 then
    Exit;
  W.Line('var');
  for I := 0 to MaxDepth - 1 do
  begin
    W.Line('  J' + IntToStr(I) + ': Integer;');
    W.Line('  ' + ValuePrefix + IntToStr(I) + ': TYamlValue;');
  end;
end;

procedure GenerateEnum(const T: TTypeModel; W: TSourceWriter);
var
  I: Integer;
  V: string;
begin
  W.Declaration('function ' + T.Name + 'ToYaml(V: ' + T.Name + '): AnsiString;');
  W.Declaration('function ' + T.Name + 'FromYaml(const V: TYamlValue): ' +
                T.Name + ';');

  W.Line('function ' + T.Name + 'ToYaml(V: ' + T.Name + '): AnsiString;');
  W.Line('begin');
  W.Line('  case V of');
  for I := 0 to Length(T.Values) - 1 do
  begin
    V := T.Values[I].Name;
    W.Line('    ' + T.Name + '.' + V + ': Result := ' + Quoted(V) + ';');
  end;
  W.Line('  end;');
  W.Line('end;');

  W.Line('function ' + T.Name + 'FromYaml(const V: TYamlValue): ' + T.Name + ';');
  W.Line('var');
  W.Line('  S: AnsiString;');
  W.Line('begin');
  W.Line('  S := V.AsString;');
  for I := 0 to Length(T.Values) - 1 do
  begin
    V := T.Values[I].Name;
    W.Line('  if S = ' + Quoted(V) + ' then');
    W.Line('    Exit(' + T.Name + '.' + V + ');');
  end;
  W.Line('  YamlError(''unknown ' + T.Name + ' value '''''' + S + '''''''');');
  W.Line('  Result := Low(' + T.Name + ');');
  W.Line('end;');
end;

procedure Generate(const T: TTypeModel; W: TSourceWriter);
var
  I: Integer;
  F: TFieldModel;
  Why: string;
  IsClass: Boolean;
  Fields: array of TFieldModel;

  procedure EmitWrites(Into: TSourceWriter);
  var
    K: Integer;
  begin
    for K := 0 to Length(Fields) - 1 do
      EmitWrite(Into, Fields[K].Resolved, 'V.' + Fields[K].Name, 'Map',
                Quoted(YamlNameOf(Fields[K])), '  ');
  end;

begin
  if T.Kind = 'enum' then
  begin
    GenerateEnum(T, W);
    Exit;
  end;
  IsClass := T.Kind = 'class';
  SetLength(Fields, 0);
  for I := 0 to Length(T.Fields) - 1 do
  begin
    F := T.Fields[I];
    if F.HasAttribute('Skip') then
      Continue;
    if not Supported(F.Resolved, Why) then
    begin
      W.Error(F, Why);
      Continue;
    end;
    SetLength(Fields, Length(Fields) + 1);
    Fields[High(Fields)] := F;
  end;

  W.Member('class procedure YamlWrite(Map: TYamlValue; const V: ' + T.Name +
           '); static;');
  W.Member('class function YamlRead(Map: TYamlValue): ' + T.Name + '; static;');
  W.Member('function ToYaml: AnsiString;');
  W.Member('class function FromYaml(const S: AnsiString): ' + T.Name + '; static;');

  { YamlWrite (the body first, to know its locals) }
  Depth := 0;
  MaxDepth := 0;
  EmitWrites(nil);
  W.Line('class procedure ' + T.Name + '.YamlWrite(Map: TYamlValue; const V: ' +
         T.Name + ');');
  EmitLocals(W, 'A');
  W.Line('begin');
  if IsClass then
  begin
    W.Line('  if V = nil then');
    W.Line('    YamlError(''nil is not a mapping'');');
  end;
  EmitWrites(W);
  W.Line('end;');

  { YamlRead }
  Depth := 0;
  MaxDepth := 0;
  for I := 0 to Length(Fields) - 1 do
    EmitRead(nil, Fields[I].Resolved, 'Item', 'V.' + Fields[I].Name, '');
  W.Line('class function ' + T.Name + '.YamlRead(Map: TYamlValue): ' + T.Name + ';');
  EmitLocals(W, 'E');
  W.Line('var');
  W.Line('  V: ' + T.Name + ';');
  W.Line('  Item: TYamlValue;');
  W.Line('begin');
  W.Line('  if not Map.IsMapping then');
  W.Line('    YamlError(''expected a mapping (' + T.Name + ')'');');
  if IsClass then
    W.Line('  V := ' + T.Name + '.Create;')
  else
    W.Line('  FillChar(V, SizeOf(V), 0);');
  for I := 0 to Length(Fields) - 1 do
  begin
    F := Fields[I];
    W.Line('  Item := Map.Get(' + Quoted(YamlNameOf(F)) + ');');
    W.Line('  if Item.Exists and not Item.IsNull then');
    W.Line('  begin');
    EmitRead(W, F.Resolved, 'Item', 'V.' + F.Name, '    ');
    W.Line('  end;');
  end;
  W.Line('  Result := V;');
  W.Line('end;');

  { ToYaml, FromYaml }
  W.Line('function ' + T.Name + '.ToYaml: AnsiString;');
  W.Line('var');
  W.Line('  D: TYamlDocument;');
  W.Line('begin');
  W.Line('  D := TYamlDocument.Create;');
  W.Line('  try');
  W.Line('    YamlWrite(D.RootMapping, Self);');
  W.Line('    Result := D.ToYaml;');
  W.Line('  finally');
  W.Line('    D.Free;');
  W.Line('  end;');
  W.Line('end;');
  W.Line('class function ' + T.Name + '.FromYaml(const S: AnsiString): ' + T.Name + ';');
  W.Line('var');
  W.Line('  D: TYamlDocument;');
  W.Line('begin');
  W.Line('  D := YamlParse(S);');
  W.Line('  try');
  W.Line('    Result := YamlRead(D.Root);');
  W.Line('  finally');
  W.Line('    D.Free;');
  W.Line('  end;');
  W.Line('end;');
end;

begin
  RunGenerator(@Generate);
end.
