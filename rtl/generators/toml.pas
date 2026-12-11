{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
generator TomlGenerator for Toml;
{ Typed TOML for unit toml: for each record, class or enumeration marked
  [Toml], code that puts it in a TTomlValue table and reads it back. Use it
  with  --generator=toml  or, in p3.json, "generators": ["toml"]; the unit
  declaring the types uses toml.

  A record or class T gets

    class procedure TomlWrite(Table: TTomlValue; const V: T); static;
    class function TomlRead(Table: TTomlValue): T; static;
    function ToToml: AnsiString;
    class function FromToml(const S: AnsiString): T; static;

  and an enumeration E the functions EToToml and EFromToml (its values by
  name).

  Fields: integers, QWord/UInt64 (up to High(Int64): TOML's integers),
  reals, strings, booleans, dynamic arrays of these and of [Toml] types,
  and [Toml] types. A class field that is nil is left out (TOML has no
  null). [Skip] leaves a field out, [TomlName('n')] names it in the TOML.
  Reading, keys the type does not have are ignored and missing ones leave
  the field's zero value. Other field types are an error at the field. }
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
    if R.HasAttribute('Toml') then
      Exit(tkNamed);
    Exit(tkOther);
  end;
  if R.Kind = 'unknown' then
  begin
    // not declared in the project: a name may have TomlWrite and TomlRead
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
                 ' not marked [Toml], cannot be read or written as TOML; ' +
                 'mark ' + R.Name + ' [Toml], or the field [Skip]'
        else
          Why := 'a field of type ' + R.Name + ' cannot be read or written ' +
                 'as TOML (only numbers, strings, booleans, dynamic arrays ' +
                 'and [Toml] types); mark it [Skip]';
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
  J, A, Call, NewTable, NewArray: string;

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
    NewTable := Into + '.AddTable';
    NewArray := Into + '.AddArray';
  end
  else
  begin
    NewTable := Into + '.PutTable(' + Name + ')';
    NewArray := Into + '.PutArray(' + Name + ')';
  end;
  case KindOf(R, Elem) of
    tkInt: Put(W, Place('Int64(' + E + ')'));
    tkUInt:
      begin
        Put(W, Ind + 'if QWord(' + E + ') > QWord(High(Int64)) then');
        Put(W, Ind + '  TomlError(''an integer too large for TOML'');');
        Put(W, Place('Int64(' + E + ')'));
      end;
    tkReal: Put(W, Place('Double(' + E + ')'));
    tkString: Put(W, Place('AnsiString(' + E + ')'));
    tkBool: Put(W, Place('Boolean(' + E + ')'));
    tkNamed:
      if R.Kind = 'enum' then
        Put(W, Place(Normalize(R.Name) + 'ToToml(' + E + ')'))
      else
      begin
        Call := Normalize(R.Name) + '.TomlWrite(' + NewTable + ', ' + E + ');';
        if R.Kind <> 'class' then
          Put(W, Ind + Call)
        else if Name = '' then
        begin
          Put(W, Ind + 'if ' + E + ' = nil then');
          Put(W, Ind + '  TomlError(''a nil element cannot be written as TOML'');');
          Put(W, Ind + Call);
        end
        else
        begin
          Put(W, Ind + 'if ' + E + ' <> nil then');
          Put(W, Ind + '  ' + Call);
        end;
      end;
    tkArray:
      begin
        J := 'J' + IntToStr(Depth);
        A := 'A' + IntToStr(Depth);
        NeedLocals;
        Put(W, Ind + A + ' := ' + NewArray + ';');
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
        Put(W, Ind + '  TomlError(''expected an unsigned integer'');');
        Put(W, Ind + Target + ' := ' + Source + '.AsInt64;');
      end;
    tkReal: Put(W, Ind + Target + ' := ' + Source + '.AsDouble;');
    tkString: Put(W, Ind + Target + ' := ' + Source + '.AsString;');
    tkBool: Put(W, Ind + Target + ' := ' + Source + '.AsBoolean;');
    tkNamed:
      if R.Kind = 'enum' then
        Put(W, Ind + Target + ' := ' + Normalize(R.Name) + 'FromToml(' + Source + ');')
      else
        Put(W, Ind + Target + ' := ' + Normalize(R.Name) + '.TomlRead(' + Source + ');');
    tkArray:
      begin
        J := 'J' + IntToStr(Depth);
        V := 'E' + IntToStr(Depth);
        NeedLocals;
        Put(W, Ind + 'if not ' + Source + '.IsArray then');
        Put(W, Ind + '  TomlError(''expected an array'');');
        Put(W, Ind + 'SetLength(' + Target + ', ' + Source + '.Count);');
        Put(W, Ind + 'for ' + J + ' := 0 to ' + Source + '.Count - 1 do');
        Put(W, Ind + 'begin');
        Put(W, Ind + '  ' + V + ' := ' + Source + '.At(' + J + ');');
        EmitRead(W, Elem, V, Target + '[' + J + ']', Ind + '  ');
        Put(W, Ind + 'end;');
        Dec(Depth);
      end;
  end;
end;

function TomlNameOf(F: TFieldModel): string;
var
  A: TAttributeModel;
begin
  A := F.FindAttribute('TomlName');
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
    W.Line('  ' + ValuePrefix + IntToStr(I) + ': TTomlValue;');
  end;
end;

procedure GenerateEnum(const T: TTypeModel; W: TSourceWriter);
var
  I: Integer;
  V: string;
begin
  W.Declaration('function ' + T.Name + 'ToToml(V: ' + T.Name + '): AnsiString;');
  W.Declaration('function ' + T.Name + 'FromToml(const V: TTomlValue): ' +
                T.Name + ';');

  W.Line('function ' + T.Name + 'ToToml(V: ' + T.Name + '): AnsiString;');
  W.Line('begin');
  W.Line('  case V of');
  for I := 0 to Length(T.Values) - 1 do
  begin
    V := T.Values[I].Name;
    W.Line('    ' + T.Name + '.' + V + ': Result := ' + Quoted(V) + ';');
  end;
  W.Line('  end;');
  W.Line('end;');

  W.Line('function ' + T.Name + 'FromToml(const V: TTomlValue): ' + T.Name + ';');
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
  W.Line('  TomlError(''unknown ' + T.Name + ' value '''''' + S + '''''''');');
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
      EmitWrite(Into, Fields[K].Resolved, 'V.' + Fields[K].Name, 'Table',
                Quoted(TomlNameOf(Fields[K])), '  ');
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

  W.Member('class procedure TomlWrite(Table: TTomlValue; const V: ' + T.Name +
           '); static;');
  W.Member('class function TomlRead(Table: TTomlValue): ' + T.Name + '; static;');
  W.Member('function ToToml: AnsiString;');
  W.Member('class function FromToml(const S: AnsiString): ' + T.Name + '; static;');

  { TomlWrite (the body first, to know its locals) }
  Depth := 0;
  MaxDepth := 0;
  EmitWrites(nil);
  W.Line('class procedure ' + T.Name + '.TomlWrite(Table: TTomlValue; const V: ' +
         T.Name + ');');
  EmitLocals(W, 'A');
  W.Line('begin');
  if IsClass then
  begin
    W.Line('  if V = nil then');
    W.Line('    TomlError(''nil cannot be written as TOML'');');
  end;
  EmitWrites(W);
  W.Line('end;');

  { TomlRead }
  Depth := 0;
  MaxDepth := 0;
  for I := 0 to Length(Fields) - 1 do
    EmitRead(nil, Fields[I].Resolved, 'Item', 'V.' + Fields[I].Name, '');
  W.Line('class function ' + T.Name + '.TomlRead(Table: TTomlValue): ' + T.Name + ';');
  EmitLocals(W, 'E');
  W.Line('var');
  W.Line('  V: ' + T.Name + ';');
  W.Line('  Item: TTomlValue;');
  W.Line('begin');
  W.Line('  if not Table.IsTable then');
  W.Line('    TomlError(''expected a table (' + T.Name + ')'');');
  if IsClass then
    W.Line('  V := ' + T.Name + '.Create;')
  else
    W.Line('  FillChar(V, SizeOf(V), 0);');
  for I := 0 to Length(Fields) - 1 do
  begin
    F := Fields[I];
    W.Line('  Item := Table.Get(' + Quoted(TomlNameOf(F)) + ');');
    W.Line('  if Item.Exists then');
    W.Line('  begin');
    EmitRead(W, F.Resolved, 'Item', 'V.' + F.Name, '    ');
    W.Line('  end;');
  end;
  W.Line('  Result := V;');
  W.Line('end;');

  { ToToml, FromToml }
  W.Line('function ' + T.Name + '.ToToml: AnsiString;');
  W.Line('var');
  W.Line('  D: TTomlDocument;');
  W.Line('begin');
  W.Line('  D := TTomlDocument.Create;');
  W.Line('  try');
  W.Line('    TomlWrite(D.Root, Self);');
  W.Line('    Result := D.ToToml;');
  W.Line('  finally');
  W.Line('    D.Free;');
  W.Line('  end;');
  W.Line('end;');
  W.Line('class function ' + T.Name + '.FromToml(const S: AnsiString): ' + T.Name + ';');
  W.Line('var');
  W.Line('  D: TTomlDocument;');
  W.Line('begin');
  W.Line('  D := TomlParse(S);');
  W.Line('  try');
  W.Line('    Result := TomlRead(D.Root);');
  W.Line('  finally');
  W.Line('    D.Free;');
  W.Line('  end;');
  W.Line('end;');
end;

begin
  RunGenerator(@Generate);
end.
