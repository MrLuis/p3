{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
generator XmlGenerator for Xml;
(* Typed XML for unit xml: for each record, class or enumeration marked [Xml]
   (or [Xml('tag')]), code that writes it with a TXmlWriter and reads it with
   a TXmlReader straight into the value (no DOM in between). Use it with
   --generator=xml or, in p3.json, "generators": ["xml"]; the unit declaring
   the types uses xml.

   A record or class T gets:

     class procedure XmlWrite(W: TXmlWriter; const V: T;
                              const Tag: AnsiString = '<DefaultTag>'); static;
     class function XmlRead(R: TXmlReader): T; static;
     function ToXml(Pretty: Boolean = False): AnsiString;
     class function FromXml(const S: AnsiString): T; static;

   An enumeration gets a type helper with XmlWrite, XmlRead, ToString and
   FromString.

   Field attributes:
     [Skip]             leaves the field out
     [XmlName('tag')]   names the child element (for arrays: each item's tag)
     [XmlWrap('outer')] wraps a dynamic array in <outer><tag>...</tag></outer>
     [XmlAttr] / [XmlAttr('name')]  stores a scalar/enum field as an attribute
     [XmlText]          stores a scalar/enum field as the element's text body *)
uses p3gen, sysutils;

type
  TKind = (tkInt, tkUInt, tkReal, tkString, tkBool, tkArray, tkNamed, tkOther);
  TRole = (frElement, frAttr, frText);

var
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

function KindOf(const TypeName: string; out Elem: string): TKind;
var
  Resolved: TResolvedType;
  T: string;
  I: Integer;
  Ident: Boolean;
begin
  T := LowerCase(Normalize(TypeName));
  Elem := '';
  // an alias or a named array of the project is what it stands for
  Resolved := ResolveType(TypeName);
  if (Resolved.Kind = 'dynarray') and (Resolved.Element <> nil) and
     (Copy(T, 1, 9) <> 'array of ') then
  begin
    Elem := Resolved.Element.Name;
    Exit(tkArray);
  end;
  if Resolved.Name <> Normalize(TypeName) then
  begin
    if (Resolved.Kind = 'integer') or (Resolved.Kind = 'unsigned') or
       (Resolved.Kind = 'float') or (Resolved.Kind = 'string') or
       (Resolved.Kind = 'boolean') then
      Exit(KindOf(Resolved.Name, Elem));
  end;
  if Pos(',' + T + ',', ',integer,longint,int64,shortint,smallint,byte,word,' +
         'cardinal,longword,dword,int8,int16,int32,uint8,uint16,uint32,' +
         'nativeint,sizeint,ptrint,') > 0 then
    Exit(tkInt);
  if Pos(',' + T + ',', ',qword,uint64,nativeuint,sizeuint,ptruint,') > 0 then
    Exit(tkUInt);
  if Pos(',' + T + ',', ',real,double,single,extended,') > 0 then
    Exit(tkReal);
  if Pos(',' + T + ',', ',string,ansistring,shortstring,utf8string,rawbytestring,') > 0 then
    Exit(tkString);
  if T = 'boolean' then
    Exit(tkBool);
  if Pos(',' + T + ',', ',pointer,pchar,pansichar,pwidechar,char,ansichar,' +
         'widechar,variant,tobject,') > 0 then
    Exit(tkOther);
  if Copy(T, 1, 9) = 'array of ' then
  begin
    Elem := Copy(Normalize(TypeName), 10, MaxInt);
    Exit(tkArray);
  end;
  Ident := T <> '';
  for I := 1 to Length(T) do
    if not (T[I] in ['a'..'z', '0'..'9', '_', '.']) then
      Ident := False;
  if Ident then
    Result := tkNamed
  else
    Result := tkOther;
end;

function Supported(const TypeName: string; Role: TRole; out Why: string): Boolean;
var
  Elem: string;
  K: TKind;
begin
  Why := '';
  K := KindOf(TypeName, Elem);
  if K = tkArray then
  begin
    if Role <> frElement then
    begin
      Why := 'an array field cannot be marked [XmlAttr] or [XmlText]';
      Exit(False);
    end;
    if KindOf(Elem, Why) = tkArray then
    begin
      Why := 'nested dynamic arrays are not supported by [Xml] without a wrapper record';
      Exit(False);
    end;
    Exit(Supported(Elem, frElement, Why));
  end;
  if K = tkOther then
  begin
    Why := 'a field of type ' + Normalize(TypeName) +
           ' cannot be read or written as XML (only numbers, strings, ' +
           'booleans, dynamic arrays and [Xml] types); mark it [Skip]';
    Exit(False);
  end;
  Result := True;
end;

function Quoted(const Name: string): string;
begin
  Result := '''' + StringReplace(Name, '''', '''''', [rfReplaceAll]) + '''';
end;

function TypeXmlTag(const T: TTypeModel): string;
var
  A: TAttributeModel;
begin
  A := T.FindAttribute('Xml');
  if (A <> nil) and (A.ArgCount > 0) then
    Exit(A.Text(0));
  A := T.FindAttribute('XmlName');
  if (A <> nil) and (A.ArgCount > 0) then
    Exit(A.Text(0));
  Result := T.Name;
end;

function FieldRole(const F: TFieldModel): TRole;
begin
  if F.HasAttribute('XmlAttr') then
    Result := frAttr
  else if F.HasAttribute('XmlText') then
    Result := frText
  else
    Result := frElement;
end;

function FieldXmlName(const F: TFieldModel): string;
var
  A: TAttributeModel;
begin
  A := F.FindAttribute('XmlAttr');
  if (A <> nil) and (A.ArgCount > 0) then
    Exit(A.Text(0));
  A := F.FindAttribute('XmlName');
  if (A <> nil) and (A.ArgCount > 0) then
    Exit(A.Text(0));
  Result := F.Name;
end;

function FieldWrapName(const F: TFieldModel): string;
var
  A: TAttributeModel;
begin
  A := F.FindAttribute('XmlWrap');
  if (A <> nil) and (A.ArgCount > 0) then
    Result := A.Text(0)
  else
    Result := '';
end;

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

procedure EmitLocals(W: TSourceWriter; const Prefix: string; ExtraCount: Integer;
                     NeedTxtVar: Boolean);
var
  I: Integer;
  S: string;
begin
  S := '';
  for I := 0 to MaxDepth - 1 do
  begin
    if S <> '' then S := S + ', ';
    S := S + Prefix + IntToStr(I);
  end;
  for I := 0 to ExtraCount - 1 do
  begin
    if S <> '' then S := S + ', ';
    S := S + 'C' + IntToStr(I);
  end;
  if (S <> '') or NeedTxtVar then
  begin
    W.Line('var');
    if S <> '' then
      W.Line('  ' + S + ': Integer;');
    if NeedTxtVar then
      W.Line('  TxtBuf: AnsiString;');
  end;
end;

procedure EmitAttrWrite(W: TSourceWriter; const TypeName, AttrTag, Expr, Ind: string);
var
  Elem: string;
begin
  case KindOf(TypeName, Elem) of
    tkInt:    Put(W, Ind + 'W.Attr(' + Quoted(AttrTag) + ', Int64(' + Expr + '));');
    tkUInt:   Put(W, Ind + 'W.AttrUInt64(' + Quoted(AttrTag) + ', ' + Expr + ');');
    tkReal:   Put(W, Ind + 'W.Attr(' + Quoted(AttrTag) + ', ' + Expr + ');');
    tkString: Put(W, Ind + 'W.Attr(' + Quoted(AttrTag) + ', ' + Expr + ');');
    tkBool:   Put(W, Ind + 'W.Attr(' + Quoted(AttrTag) + ', ' + Expr + ');');
    tkNamed:  Put(W, Ind + 'W.Attr(' + Quoted(AttrTag) + ', ' + Expr + '.ToString);');
  end;
end;

procedure EmitTextWrite(W: TSourceWriter; const TypeName, Expr, Ind: string);
var
  Elem: string;
begin
  case KindOf(TypeName, Elem) of
    tkInt:    Put(W, Ind + 'W.Value(Int64(' + Expr + '));');
    tkUInt:   Put(W, Ind + 'W.ValueUInt64(' + Expr + ');');
    tkReal:   Put(W, Ind + 'W.Value(' + Expr + ');');
    tkString: Put(W, Ind + 'W.Text(' + Expr + ');');
    tkBool:   Put(W, Ind + 'W.Value(' + Expr + ');');
    tkNamed:  Put(W, Ind + 'W.Text(' + Expr + '.ToString);');
  end;
end;

procedure EmitSingleElemWrite(W: TSourceWriter; const TypeName, ElemTag, Expr, Ind: string);
var
  Elem: string;
begin
  case KindOf(TypeName, Elem) of
    tkInt:    Put(W, Ind + 'W.Element(' + Quoted(ElemTag) + ', Int64(' + Expr + '));');
    tkUInt:
      begin
        Put(W, Ind + 'W.StartElement(' + Quoted(ElemTag) + ');');
        Put(W, Ind + 'W.ValueUInt64(' + Expr + ');');
        Put(W, Ind + 'W.EndElement;');
      end;
    tkReal:   Put(W, Ind + 'W.Element(' + Quoted(ElemTag) + ', ' + Expr + ');');
    tkString: Put(W, Ind + 'W.Element(' + Quoted(ElemTag) + ', ' + Expr + ');');
    tkBool:   Put(W, Ind + 'W.Element(' + Quoted(ElemTag) + ', ' + Expr + ');');
    tkNamed:  Put(W, Ind + Normalize(TypeName) + '.XmlWrite(W, ' + Expr + ', ' + Quoted(ElemTag) + ');');
  end;
end;

procedure EmitElemFieldWrite(W: TSourceWriter; const F: TFieldModel;
                             const Expr, Ind: string);
var
  Elem, Tag, Wrap, J: string;
begin
  Tag := FieldXmlName(F);
  if KindOf(F.TypeName, Elem) = tkArray then
  begin
    Wrap := FieldWrapName(F);
    J := 'J' + IntToStr(Depth);
    NeedLocals;
    if Wrap <> '' then
      Put(W, Ind + 'W.StartElement(' + Quoted(Wrap) + ');');
    Put(W, Ind + 'for ' + J + ' := 0 to High(' + Expr + ') do');
    Put(W, Ind + 'begin');
    EmitSingleElemWrite(W, Elem, Tag, Expr + '[' + J + ']', Ind + '  ');
    Put(W, Ind + 'end;');
    if Wrap <> '' then
      Put(W, Ind + 'W.EndElement;');
    Dec(Depth);
  end
  else
    EmitSingleElemWrite(W, F.TypeName, Tag, Expr, Ind);
end;

procedure EmitScalarFromStr(W: TSourceWriter; const TypeName, Target, StrExpr, Ind: string);
var
  Elem: string;
begin
  case KindOf(TypeName, Elem) of
    tkInt:    Put(W, Ind + Target + ' := R.ParseTextInt64(' + StrExpr + ');');
    tkUInt:   Put(W, Ind + Target + ' := R.ParseTextUInt64(' + StrExpr + ');');
    tkReal:   Put(W, Ind + Target + ' := R.ParseTextDouble(' + StrExpr + ');');
    tkString: Put(W, Ind + Target + ' := ' + StrExpr + ';');
    tkBool:   Put(W, Ind + Target + ' := R.ParseTextBoolean(' + StrExpr + ');');
    tkNamed:  Put(W, Ind + Target + ' := ' + Normalize(TypeName) + '.FromString(' + StrExpr + ');');
  end;
end;

procedure EmitSingleElemRead(W: TSourceWriter; const TypeName, Target, Ind: string);
var
  Elem: string;
begin
  case KindOf(TypeName, Elem) of
    tkInt:    Put(W, Ind + Target + ' := R.AsInt64;');
    tkUInt:   Put(W, Ind + Target + ' := R.AsUInt64;');
    tkReal:   Put(W, Ind + Target + ' := R.AsDouble;');
    tkString: Put(W, Ind + Target + ' := R.ReadElementText;');
    tkBool:   Put(W, Ind + Target + ' := R.AsBoolean;');
    tkNamed:  Put(W, Ind + Target + ' := ' + Normalize(TypeName) + '.XmlRead(R);');
  end;
end;

procedure GenerateEnum(const T: TTypeModel; W: TSourceWriter);
var
  I: Integer;
  H, V: string;
begin
  H := T.Name + 'Xml';
  W.Declaration('{$modeswitch typehelpers}');
  W.Declaration('type');
  W.Declaration('  ' + H + ' = type helper for ' + T.Name);
  W.Declaration('    class procedure XmlWrite(W: TXmlWriter; V: ' + T.Name +
                '; const Tag: AnsiString = ''''); static;');
  W.Declaration('    class function XmlRead(R: TXmlReader): ' + T.Name + '; static;');
  W.Declaration('    function ToString: AnsiString;');
  W.Declaration('    class function FromString(const S: AnsiString): ' + T.Name + '; static;');
  W.Declaration('  end;');

  W.Line('function ' + H + '.ToString: AnsiString;');
  W.Line('begin');
  W.Line('  case Self of');
  for I := 0 to Length(T.Values) - 1 do
  begin
    V := T.Values[I].Name;
    W.Line('    ' + T.Name + '.' + V + ': Result := ' + Quoted(V) + ';');
  end;
  W.Line('  end;');
  W.Line('end;');

  W.Line('class function ' + H + '.FromString(const S: AnsiString): ' + T.Name + ';');
  W.Line('begin');
  for I := 0 to Length(T.Values) - 1 do
  begin
    V := T.Values[I].Name;
    W.Line('  if S = ' + Quoted(V) + ' then');
    W.Line('    Exit(' + T.Name + '.' + V + ');');
  end;
  W.Line('  raise EXmlError.Create(''unknown ' + T.Name + ' value '''''' + S + '''''''');');
  W.Line('  Result := Low(' + T.Name + ');');
  W.Line('end;');

  W.Line('class procedure ' + H + '.XmlWrite(W: TXmlWriter; V: ' + T.Name +
         '; const Tag: AnsiString);');
  W.Line('begin');
  W.Line('  if Tag <> '''' then');
  W.Line('    W.Element(Tag, V.ToString)');
  W.Line('  else');
  W.Line('    W.Text(V.ToString);');
  W.Line('end;');

  W.Line('class function ' + H + '.XmlRead(R: TXmlReader): ' + T.Name + ';');
  W.Line('begin');
  W.Line('  if R.Token = xtStartElement then');
  W.Line('    Result := FromString(R.ReadElementText)');
  W.Line('  else');
  W.Line('    Result := FromString(R.AsString);');
  W.Line('end;');
end;

procedure Generate(const T: TTypeModel; W: TSourceWriter);
var
  I, ArrCounter, MyCounter: Integer;
  F, TextField: TFieldModel;
  Role: TRole;
  Why, RootTag, Elem, Tag, Wrap, CVar: string;
  IsClass, HasTextField, First: Boolean;
  AttrFields, ElemFields: array of TFieldModel;
  ElemArrIdx: array of Integer;
begin
  if T.Kind = 'enum' then
  begin
    GenerateEnum(T, W);
    Exit;
  end;
  IsClass := T.Kind = 'class';
  RootTag := TypeXmlTag(T);
  SetLength(AttrFields, 0);
  SetLength(ElemFields, 0);
  SetLength(ElemArrIdx, 0);
  HasTextField := False;
  ArrCounter := 0;

  for I := 0 to Length(T.Fields) - 1 do
  begin
    F := T.Fields[I];
    if F.HasAttribute('Skip') then
      Continue;
    Role := FieldRole(F);
    if not Supported(F.TypeName, Role, Why) then
    begin
      W.Error(F, Why);
      Continue;
    end;
    case Role of
      frAttr:
        begin
          SetLength(AttrFields, Length(AttrFields) + 1);
          AttrFields[High(AttrFields)] := F;
        end;
      frText:
        begin
          if HasTextField then
          begin
            W.Error(F, 'at most one field of ' + T.Name + ' may be marked [XmlText]');
            Continue;
          end;
          HasTextField := True;
          TextField := F;
        end;
      frElement:
        begin
          SetLength(ElemFields, Length(ElemFields) + 1);
          ElemFields[High(ElemFields)] := F;
          SetLength(ElemArrIdx, Length(ElemFields));
          if KindOf(F.TypeName, Elem) = tkArray then
          begin
            ElemArrIdx[High(ElemArrIdx)] := ArrCounter;
            Inc(ArrCounter);
          end
          else
            ElemArrIdx[High(ElemArrIdx)] := -1;
        end;
    end;
  end;

  W.Member('class procedure XmlWrite(W: TXmlWriter; const V: ' + T.Name +
           '; const Tag: AnsiString = ' + Quoted(RootTag) + '); static;');
  W.Member('class function XmlRead(R: TXmlReader): ' + T.Name + '; static;');
  W.Member('function ToXml(Pretty: Boolean = False): AnsiString;');
  W.Member('class function FromXml(const S: AnsiString): ' + T.Name + '; static;');

  { XmlWrite }
  Depth := 0;
  MaxDepth := 0;
  for I := 0 to High(ElemFields) do
    EmitElemFieldWrite(nil, ElemFields[I], 'V.' + ElemFields[I].Name, '  ');
  W.Line('class procedure ' + T.Name + '.XmlWrite(W: TXmlWriter; const V: ' +
         T.Name + '; const Tag: AnsiString);');
  EmitLocals(W, 'J', 0, False);
  W.Line('begin');
  if IsClass then
  begin
    W.Line('  if V = nil then');
    W.Line('    Exit;');
  end;
  W.Line('  W.StartElement(Tag);');
  for I := 0 to High(AttrFields) do
    EmitAttrWrite(W, AttrFields[I].TypeName, FieldXmlName(AttrFields[I]),
                  'V.' + AttrFields[I].Name, '  ');
  if HasTextField then
    EmitTextWrite(W, TextField.TypeName, 'V.' + TextField.Name, '  ');
  for I := 0 to High(ElemFields) do
    EmitElemFieldWrite(W, ElemFields[I], 'V.' + ElemFields[I].Name, '  ');
  W.Line('  W.EndElement;');
  W.Line('end;');

  { XmlRead }
  Depth := 0;
  MaxDepth := 0;
  W.Line('class function ' + T.Name + '.XmlRead(R: TXmlReader): ' + T.Name + ';');
  EmitLocals(W, 'N', ArrCounter + Integer(Length(AttrFields) > 0), HasTextField);
  W.Line('var');
  W.Line('  V: ' + T.Name + ';');
  W.Line('begin');
  if IsClass then
    W.Line('  V := ' + T.Name + '.Create;')
  else
    W.Line('  FillChar(V, SizeOf(V), 0);');
  W.Line('  if R.Token <> xtStartElement then');
  W.Line('    R.Expected(''an element (' + T.Name + ')'');');

  { Read attributes }
  if Length(AttrFields) > 0 then
  begin
    CVar := 'C' + IntToStr(ArrCounter);
    W.Line('  for ' + CVar + ' := 0 to R.AttrCount - 1 do');
    First := True;
    for I := 0 to High(AttrFields) do
    begin
      F := AttrFields[I];
      if First then
        W.Line('    if R.AttrNameEquals(' + CVar + ', ' + Quoted(FieldXmlName(F)) + ') then')
      else
        W.Line('    else if R.AttrNameEquals(' + CVar + ', ' + Quoted(FieldXmlName(F)) + ') then');
      First := False;
      case KindOf(F.TypeName, Elem) of
        tkInt:    W.Line('      V.' + F.Name + ' := R.AttrAsInt64(' + CVar + ')');
        tkUInt:   W.Line('      V.' + F.Name + ' := R.AttrAsUInt64(' + CVar + ')');
        tkReal:   W.Line('      V.' + F.Name + ' := R.AttrAsDouble(' + CVar + ')');
        tkString: W.Line('      V.' + F.Name + ' := R.AttrValue(' + CVar + ')');
        tkBool:   W.Line('      V.' + F.Name + ' := R.AttrAsBoolean(' + CVar + ')');
        tkNamed:  W.Line('      V.' + F.Name + ' := ' + Normalize(F.TypeName) + '.FromString(R.AttrValue(' + CVar + '))');
      end;
    end;
    W.Line('  ;');
  end;

  for I := 0 to High(ElemFields) do
    if ElemArrIdx[I] >= 0 then
    begin
      W.Line('  SetLength(V.' + ElemFields[I].Name + ', 0);');
      W.Line('  C' + IntToStr(ElemArrIdx[I]) + ' := 0;');
    end;
  if HasTextField then
    W.Line('  TxtBuf := '''';');

  W.Line('  while R.Read and (R.Token <> xtEndElement) do');
  W.Line('  begin');
  if HasTextField then
  begin
    W.Line('    if R.Token in [xtText, xtCData] then');
    W.Line('    begin');
    W.Line('      TxtBuf := TxtBuf + R.AsString;');
    W.Line('      Continue;');
    W.Line('    end;');
  end;
  W.Line('    if R.Token = xtStartElement then');
  First := True;
  for I := 0 to High(ElemFields) do
  begin
    F := ElemFields[I];
    Tag := FieldXmlName(F);
    MyCounter := ElemArrIdx[I];
    if MyCounter >= 0 then
    begin
      KindOf(F.TypeName, Elem);
      Wrap := FieldWrapName(F);
      CVar := 'C' + IntToStr(MyCounter);
      if Wrap <> '' then
      begin
        if First then
          W.Line('      if R.NameEquals(' + Quoted(Wrap) + ') then')
        else
          W.Line('      else if R.NameEquals(' + Quoted(Wrap) + ') then');
        First := False;
        W.Line('      begin');
        W.Line('        while R.Read and (R.Token <> xtEndElement) do');
        W.Line('          if R.Token = xtStartElement then');
        W.Line('            if R.NameEquals(' + Quoted(Tag) + ') then');
        W.Line('            begin');
        W.Line('              if ' + CVar + ' = Length(V.' + F.Name + ') then');
        W.Line('                SetLength(V.' + F.Name + ', ' + CVar + ' * 2 + 2);');
        EmitSingleElemRead(W, Elem, 'V.' + F.Name + '[' + CVar + ']', '              ');
        W.Line('              Inc(' + CVar + ');');
        W.Line('            end');
        W.Line('            else');
        W.Line('              R.Skip;');
        W.Line('      end')
      end
      else
      begin
        if First then
          W.Line('      if R.NameEquals(' + Quoted(Tag) + ') then')
        else
          W.Line('      else if R.NameEquals(' + Quoted(Tag) + ') then');
        First := False;
        W.Line('      begin');
        W.Line('        if ' + CVar + ' = Length(V.' + F.Name + ') then');
        W.Line('          SetLength(V.' + F.Name + ', ' + CVar + ' * 2 + 2);');
        EmitSingleElemRead(W, Elem, 'V.' + F.Name + '[' + CVar + ']', '        ');
        W.Line('        Inc(' + CVar + ');');
        W.Line('      end');
      end;
    end
    else
    begin
      if First then
        W.Line('      if R.NameEquals(' + Quoted(Tag) + ') then')
      else
        W.Line('      else if R.NameEquals(' + Quoted(Tag) + ') then');
      First := False;
      W.Line('      begin');
      EmitSingleElemRead(W, F.TypeName, 'V.' + F.Name, '        ');
      W.Line('      end');
    end;
  end;
  if First then
    W.Line('      R.Skip;')
  else
  begin
    W.Line('      else');
    W.Line('        R.Skip;');
  end;
  W.Line('  end;');

  for I := 0 to High(ElemFields) do
    if ElemArrIdx[I] >= 0 then
    begin
      CVar := 'C' + IntToStr(ElemArrIdx[I]);
      W.Line('  if ' + CVar + ' <> Length(V.' + ElemFields[I].Name + ') then');
      W.Line('    SetLength(V.' + ElemFields[I].Name + ', ' + CVar + ');');
    end;
  if HasTextField then
  begin
    if KindOf(TextField.TypeName, Elem) = tkString then
      W.Line('  V.' + TextField.Name + ' := TxtBuf;')
    else
    begin
      W.Line('  if XmlHasNonSpace(TxtBuf) then');
      EmitScalarFromStr(W, TextField.TypeName, 'V.' + TextField.Name, 'TxtBuf', '    ');
    end;
  end;
  W.Line('  Result := V;');
  W.Line('end;');

  { ToXml, FromXml }
  W.Line('function ' + T.Name + '.ToXml(Pretty: Boolean): AnsiString;');
  W.Line('var');
  W.Line('  W: TXmlWriter;');
  W.Line('begin');
  W.Line('  W := TXmlWriter.Create(Pretty);');
  W.Line('  try');
  W.Line('    XmlWrite(W, Self, ' + Quoted(RootTag) + ');');
  W.Line('    Result := W.AsXml;');
  W.Line('  finally');
  W.Line('    W.Free;');
  W.Line('  end;');
  W.Line('end;');

  W.Line('class function ' + T.Name + '.FromXml(const S: AnsiString): ' + T.Name + ';');
  W.Line('var');
  W.Line('  R: TXmlReader;');
  W.Line('begin');
  W.Line('  R := TXmlReader.Create(S);');
  W.Line('  try');
  W.Line('    while R.Read and (R.Token <> xtStartElement) do');
  W.Line('      ;');
  W.Line('    Result := XmlRead(R);');
  W.Line('    while R.Read do');
  W.Line('      ;');
  W.Line('  finally');
  W.Line('    R.Free;');
  W.Line('  end;');
  W.Line('end;');
end;

begin
  RunGenerator(@Generate);
end.
