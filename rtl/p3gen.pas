{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit p3gen;
{ Source generators: what a generator program uses.

  A generator is a program that starts `generator Name for Attr;`, uses this
  unit, declares  procedure Generate(const T: TTypeModel; W: TSourceWriter)
  and calls RunGenerator(@Generate) in its main block. The compiler builds
  and runs it before compiling the project (p3 --generator=FILE ...): it
  reads, on its standard input, a description of every type marked [Attr],
  and writes, on its standard output, what Generate says through the
  writer. The compiler includes that Pascal source in the unit (or program)
  that declares the type: the member declarations W.Member(...) go in a
  `partial` half of the type, the lines W.Line(...) after the unit's other
  declarations (so they are method bodies, as in an implementation part),
  and the lines W.Declaration(...) next to the type (a type helper, for an
  enumeration, which cannot be partial).

  The types are records, classes and enumerations (with their values).
  The description is syntactic: names, types as written, attributes with
  literal arguments, source locations. It is the same for every run, and
  so is a generator's output.

  A type as written can be resolved (ResolveType, or the Resolved of a
  field, a parameter or a method's ResolvedResult): its Kind (enum, record,
  class, array, integer, ...), the type an alias stands for, the element
  of an array, and the attributes of the declared type, so that a generator
  need not guess from the name what a TRole or a TAddress is. The types
  known are those declared in the project's sources (not in the library).

  Generators run in the order of p3.json, and each sees what the earlier
  ones declared for a type (TTypeModel.Generated): a [Validate] generator
  can call a method that a [Json] generator wrote. Two generators declaring
  the same thing for a type is an error. }

interface

type
  { an attribute's argument: Kind is 'int', 'real', 'string', 'bool' or
    'ident' (a name, or any other expression, as written) }
  TAttributeArg = record
    Kind: string;
    Text: string;
  end;

  TAttributeModel = class
  public
    Name: string;
    Line, Col: Integer;
    Args: array of TAttributeArg;
    function ArgCount: Integer;
    { the text of argument I (the value of a string argument) }
    function Text(I: Integer): string;
    function IntValue(I: Integer): Int64;
    function BoolValue(I: Integer): Boolean;
  end;

  { a type as written, resolved (see ResolveType) }
  TResolvedType = class
  public
    { 'integer', 'unsigned', 'float', 'boolean', 'char', 'string', 'enum',
      'record', 'class', 'interface', 'array' (static), 'dynarray', 'set',
      'pointer', 'procedural' or 'unknown' (not declared in the project) }
    Kind: string;
    { the declared type's name (an alias is followed), or the type as
      written for a builtin or an unknown one }
    Name: string;
    { the elements of an array or a set; nil for any other type }
    Element: TResolvedType;
    { the names of the attributes of the declared type }
    Attributes: array of string;
    function HasAttribute(const AName: string): Boolean;
    { integer, unsigned or float }
    function IsNumeric: Boolean;
  end;

  TParamModel = class
  public
    Name: string;
    TypeName: string;
    Mode: string; { 'value', 'var', 'const' or 'out' }
    function Resolved: TResolvedType;
  end;

  { what a type, field and method have in common }
  TMemberModel = class
  public
    Name: string;
    Visibility: string; { 'public', 'private', 'protected', ... }
    Line, Col: Integer;
    Attributes: array of TAttributeModel;
    function HasAttribute(const AName: string): Boolean;
    { nil if there is none; the name is compared without regard to case }
    function FindAttribute(const AName: string): TAttributeModel;
  end;

  TFieldModel = class(TMemberModel)
  public
    TypeName: string; { as written }
    function Resolved: TResolvedType;
  end;

  TMethodModel = class(TMemberModel)
  public
    Kind: string; { 'procedure', 'function', 'constructor', 'destructor' }
    ResultType: string; { as written; empty for a procedure }
    IsStatic: Boolean; { a class method }
    Params: array of TParamModel;
    { the result type resolved; nil for a procedure }
    function ResolvedResult: TResolvedType;
  end;

  { a member an earlier generator declared for the type }
  TGeneratedMember = class
  public
    Generator: string;
    Kind: string; { 'function', 'procedure', 'constructor', 'destructor',
                    'property' or 'field' }
    Name: string;
    Text: string; { the declaration as that generator wrote it }
  end;

  TTypeModel = class(TMemberModel)
  public
    Kind: string; { 'record', 'class' or 'enum' }
    Parent: string; { the written parent class, if any }
    Fields: array of TFieldModel;
    Methods: array of TMethodModel;
    Values: array of TMemberModel; { an enumeration's, in order }
    Generated: array of TGeneratedMember; { by the generators before this one }
    { nil if no earlier generator declared a member with this name }
    function FindGenerated(const AName: string): TGeneratedMember;
  end;

  TSourceWriter = class
  private
    FType: TTypeModel;
  public
    { a declaration in the generated half of the type: 'function ToJson: string;' }
    procedure Member(const Decl: string);
    { a line of source after the unit's declarations: a method body }
    procedure Line(const S: string);
    { a line of a declaration next to the type (in the interface of its
      unit), such as a type helper for an enumeration, which cannot be
      partial: 'type TColorHelper = type helper for TColor' }
    procedure Declaration(const S: string);
    { a diagnostic at the declaration of M (a type, field or method) }
    procedure Error(M: TMemberModel; const Msg: string);
    procedure Warning(M: TMemberModel; const Msg: string);
  end;

  TGenerateProc = procedure(const T: TTypeModel; W: TSourceWriter);

{ The type written as TypeText (a name, 'array of T', 'set of T', ...),
  resolved. The result is valid until the program ends. }
function ResolveType(const TypeText: string): TResolvedType;

{ Reads the model on the standard input, calls Gen for each type, and
  writes the result on the standard output. }
procedure RunGenerator(Gen: TGenerateProc);

implementation

function LowerStr(const S: string): string;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if (Result[I] >= 'A') and (Result[I] <= 'Z') then
      Result[I] := Chr(Ord(Result[I]) + 32);
end;

function ToInt(const S: string): Int64;
var
  I: Integer;
  Neg: Boolean;
begin
  Result := 0;
  Neg := False;
  for I := 1 to Length(S) do
    if (I = 1) and (S[I] = '-') then
      Neg := True
    else if (S[I] >= '0') and (S[I] <= '9') then
      Result := Result * 10 + (Ord(S[I]) - 48);
  if Neg then
    Result := -Result;
end;

{ --- the types of the project, and the resolution of a type as written }

type
  TKnownType = record
    Name: string; { lower case }
    Kind: string;
    Target: string;
    Attrs: string; { comma-separated }
  end;

var
  Known: array of TKnownType;

function TResolvedType.HasAttribute(const AName: string): Boolean;
var
  I: Integer;
  L: string;
begin
  L := LowerStr(AName);
  Result := False;
  for I := 0 to Length(Attributes) - 1 do
    if LowerStr(Attributes[I]) = L then
      Exit(True);
end;

function TResolvedType.IsNumeric: Boolean;
begin
  Result := (Kind = 'integer') or (Kind = 'unsigned') or (Kind = 'float');
end;

{ the type with one blank between words, without a trailing '?' }
function NormalizeType(const S: string): string;
var
  I: Integer;
  Blank: Boolean;
begin
  Result := '';
  Blank := False;
  for I := 1 to Length(S) do
    if (S[I] = ' ') or (S[I] = #9) or (S[I] = #10) or (S[I] = #13) then
      Blank := Result <> ''
    else
    begin
      if Blank then
        Result := Result + ' ';
      Blank := False;
      Result := Result + S[I];
    end;
  if (Result <> '') and (Result[Length(Result)] = '?') then
    Result := Copy(Result, 1, Length(Result) - 1);
end;

function StartsWith(const S, Prefix: string): Boolean;
begin
  Result := Copy(S, 1, Length(Prefix)) = Prefix;
end;

function MakeResolved(const AKind, AName: string): TResolvedType;
begin
  Result := TResolvedType.Create;
  Result.Kind := AKind;
  Result.Name := AName;
end;

procedure AddAttrNames(R: TResolvedType; const Attrs: string);
var
  I, Start: Integer;
begin
  Start := 1;
  for I := 1 to Length(Attrs) + 1 do
    if (I > Length(Attrs)) or (Attrs[I] = ',') then
    begin
      if I > Start then
      begin
        SetLength(R.Attributes, Length(R.Attributes) + 1);
        R.Attributes[Length(R.Attributes) - 1] := Copy(Attrs, Start, I - Start);
      end;
      Start := I + 1;
    end;
end;

{ the type of a builtin name, or '' }
function BuiltinKind(const L: string): string;
begin
  Result := '';
  if Pos(',' + L + ',', ',integer,longint,int64,shortint,smallint,int8,int16,' +
         'int32,nativeint,sizeint,ptrint,') > 0 then
    Result := 'integer'
  else if Pos(',' + L + ',', ',byte,word,cardinal,longword,dword,qword,uint8,' +
              'uint16,uint32,uint64,nativeuint,sizeuint,ptruint,') > 0 then
    Result := 'unsigned'
  else if Pos(',' + L + ',', ',real,double,single,extended,currency,') > 0 then
    Result := 'float'
  else if Pos(',' + L + ',', ',boolean,bytebool,wordbool,longbool,') > 0 then
    Result := 'boolean'
  else if Pos(',' + L + ',', ',char,ansichar,widechar,') > 0 then
    Result := 'char'
  else if Pos(',' + L + ',', ',string,ansistring,shortstring,utf8string,' +
              'rawbytestring,unicodestring,widestring,') > 0 then
    Result := 'string'
  else if Pos(',' + L + ',', ',pointer,pchar,pansichar,pwidechar,') > 0 then
    Result := 'pointer'
  else if L = 'tobject' then
    Result := 'class';
end;

function ResolveDepth(const TypeText: string; Depth: Integer): TResolvedType;
var
  T, L, B, Q: string;
  I, Level, P: Integer;
  K: Integer;
  Ok: Boolean;
begin
  T := NormalizeType(TypeText);
  L := LowerStr(T);
  Result := MakeResolved('unknown', T);
  if (T = '') or (Depth > 16) then
    Exit;
  if StartsWith(L, 'array of ') then
  begin
    Result := MakeResolved('dynarray', T);
    Result.Element := ResolveDepth(Copy(T, 10, MaxInt), Depth + 1);
    Exit;
  end;
  if StartsWith(L, 'array[') or StartsWith(L, 'array [') then
  begin
    Level := 0;
    P := 0;
    for I := 1 to Length(T) do
    begin
      if T[I] = '[' then
        Inc(Level)
      else if T[I] = ']' then
      begin
        Dec(Level);
        if (Level = 0) and (P = 0) then
          P := I;
      end;
    end;
    Result := MakeResolved('array', T);
    if (P > 0) and (Copy(L, P + 1, 4) = ' of ') then
      Result.Element := ResolveDepth(Copy(T, P + 5, MaxInt), Depth + 1);
    Exit;
  end;
  if StartsWith(L, 'set of ') then
  begin
    Result := MakeResolved('set', T);
    Result.Element := ResolveDepth(Copy(T, 8, MaxInt), Depth + 1);
    Exit;
  end;
  if T[1] = '^' then
  begin
    Result.Kind := 'pointer';
    Exit;
  end;
  if StartsWith(L, 'procedure') or StartsWith(L, 'function') or
     StartsWith(L, 'reference to') then
  begin
    Result.Kind := 'procedural';
    Exit;
  end;
  // a name: the last part of Unit.Name
  Ok := True;
  for I := 1 to Length(L) do
    if not (L[I] in ['a'..'z', '0'..'9', '_', '.']) then
      Ok := False;
  if not Ok then
    Exit;
  P := 0;
  for I := 1 to Length(L) do
    if L[I] = '.' then
      P := I;
  Q := Copy(L, P + 1, MaxInt);
  B := Copy(T, P + 1, MaxInt);
  for K := 0 to Length(Known) - 1 do
    if Known[K].Name = Q then
    begin
      if Known[K].Kind = 'alias' then
      begin
        Result := ResolveDepth(Known[K].Target, Depth + 1);
        Exit;
      end;
      if (Known[K].Kind = 'array') or (Known[K].Kind = 'dynarray') or
         (Known[K].Kind = 'set') then
      begin
        Result := ResolveDepth(Known[K].Target, Depth + 1);
        Result.Name := B;
      end
      else if Known[K].Kind = 'subrange' then
        Result := MakeResolved('integer', B)
      else if Known[K].Kind = 'other' then
        Result := MakeResolved('unknown', B)
      else
        Result := MakeResolved(Known[K].Kind, B);
      AddAttrNames(Result, Known[K].Attrs);
      Exit;
    end;
  B := BuiltinKind(Q);
  if B <> '' then
    Result := MakeResolved(B, T);
end;

function ResolveType(const TypeText: string): TResolvedType;
begin
  Result := ResolveDepth(TypeText, 0);
end;

function TParamModel.Resolved: TResolvedType;
begin
  Result := ResolveType(TypeName);
end;

function TFieldModel.Resolved: TResolvedType;
begin
  Result := ResolveType(TypeName);
end;

function TMethodModel.ResolvedResult: TResolvedType;
begin
  if ResultType = '' then
    Result := nil
  else
    Result := ResolveType(ResultType);
end;

function TTypeModel.FindGenerated(const AName: string): TGeneratedMember;
var
  I: Integer;
  L: string;
begin
  L := LowerStr(AName);
  Result := nil;
  for I := 0 to Length(Generated) - 1 do
    if LowerStr(Generated[I].Name) = L then
      Exit(Generated[I]);
end;

function TAttributeModel.ArgCount: Integer;
begin
  Result := Length(Args);
end;

function TAttributeModel.Text(I: Integer): string;
begin
  Result := Args[I].Text;
end;

function TAttributeModel.IntValue(I: Integer): Int64;
begin
  Result := ToInt(Args[I].Text);
end;

function TAttributeModel.BoolValue(I: Integer): Boolean;
begin
  Result := Args[I].Text = 'true';
end;

function TMemberModel.FindAttribute(const AName: string): TAttributeModel;
var
  I: Integer;
  L: string;
begin
  L := LowerStr(AName);
  Result := nil;
  for I := 0 to Length(Attributes) - 1 do
    if LowerStr(Attributes[I].Name) = L then
      Exit(Attributes[I]);
end;

function TMemberModel.HasAttribute(const AName: string): Boolean;
begin
  Result := FindAttribute(AName) <> nil;
end;

{ --- the output: one fact per line, tab-separated, \ tab and newline escaped }

function Escape(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    case S[I] of
      '\': Result := Result + '\\';
      #9: Result := Result + '\t';
      #10: Result := Result + '\n';
      #13: Result := Result + '\r';
    else
      Result := Result + S[I];
    end;
end;

function Unescape(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if (S[I] = '\') and (I < Length(S)) then
    begin
      Inc(I);
      case S[I] of
        't': Result := Result + #9;
        'n': Result := Result + #10;
        'r': Result := Result + #13;
      else
        Result := Result + S[I];
      end;
    end
    else
      Result := Result + S[I];
    Inc(I);
  end;
end;

procedure TSourceWriter.Member(const Decl: string);
begin
  WriteLn('member'#9, Escape(Decl));
end;

procedure TSourceWriter.Declaration(const S: string);
begin
  WriteLn('decl'#9, Escape(S));
end;

procedure TSourceWriter.Line(const S: string);
begin
  WriteLn('line'#9, Escape(S));
end;

procedure TSourceWriter.Error(M: TMemberModel; const Msg: string);
begin
  WriteLn('error'#9, M.Line, #9, M.Col, #9, Escape(Msg));
end;

procedure TSourceWriter.Warning(M: TMemberModel; const Msg: string);
begin
  WriteLn('warning'#9, M.Line, #9, M.Col, #9, Escape(Msg));
end;

{ --- the input }

{ the fields of a line, split at its tabs }
procedure Split(const Line: string; var Fs: array of string; var Count: Integer);
var
  I, Start: Integer;
begin
  Count := 0;
  Start := 1;
  for I := 1 to Length(Line) + 1 do
    if (I > Length(Line)) or (Line[I] = #9) then
    begin
      if Count < Length(Fs) then
        Fs[Count] := Unescape(Copy(Line, Start, I - Start));
      Inc(Count);
      Start := I + 1;
    end;
end;

procedure RunGenerator(Gen: TGenerateProc);
var
  Line: string;
  Fs: array[0..9] of string;
  N: Integer;
  T: TTypeModel;
  Field: TFieldModel;
  Method: TMethodModel;
  Cur: TMemberModel; { what attr lines belong to }
  Value: TMemberModel;
  A: TAttributeModel;
  P: TParamModel;
  Arg: TAttributeArg;
  G: TGeneratedMember;
  W: TSourceWriter;
begin
  W := TSourceWriter.Create;
  T := nil;
  Cur := nil;
  A := nil;
  while not Eof do
  begin
    ReadLn(Line);
    if Line = '' then
      Continue;
    Split(Line, Fs, N);
    if Fs[0] = 'type' then
    begin
      T := TTypeModel.Create;
      T.Name := Fs[1];
      T.Kind := Fs[2];
      T.Parent := Fs[3];
      T.Visibility := 'public';
      T.Line := Integer(ToInt(Fs[4]));
      T.Col := Integer(ToInt(Fs[5]));
      Cur := T;
    end
    else if Fs[0] = 'field' then
    begin
      Field := TFieldModel.Create;
      Field.Name := Fs[1];
      Field.TypeName := Fs[2];
      Field.Visibility := Fs[3];
      Field.Line := Integer(ToInt(Fs[4]));
      Field.Col := Integer(ToInt(Fs[5]));
      SetLength(T.Fields, Length(T.Fields) + 1);
      T.Fields[Length(T.Fields) - 1] := Field;
      Cur := Field;
    end
    else if Fs[0] = 'method' then
    begin
      Method := TMethodModel.Create;
      Method.Name := Fs[1];
      Method.Kind := Fs[2];
      Method.ResultType := Fs[3];
      Method.Visibility := Fs[4];
      Method.IsStatic := Fs[5] = '1';
      Method.Line := Integer(ToInt(Fs[6]));
      Method.Col := Integer(ToInt(Fs[7]));
      SetLength(T.Methods, Length(T.Methods) + 1);
      T.Methods[Length(T.Methods) - 1] := Method;
      Cur := Method;
    end
    else if Fs[0] = 'param' then
    begin
      P := TParamModel.Create;
      P.Name := Fs[1];
      P.TypeName := Fs[2];
      P.Mode := Fs[3];
      SetLength(Method.Params, Length(Method.Params) + 1);
      Method.Params[Length(Method.Params) - 1] := P;
    end
    else if Fs[0] = 'value' then
    begin
      Value := TMemberModel.Create;
      Value.Name := Fs[1];
      Value.Visibility := 'public';
      Value.Line := Integer(ToInt(Fs[2]));
      Value.Col := Integer(ToInt(Fs[3]));
      SetLength(T.Values, Length(T.Values) + 1);
      T.Values[Length(T.Values) - 1] := Value;
      Cur := Value;
    end
    else if Fs[0] = 'attr' then
    begin
      A := TAttributeModel.Create;
      A.Name := Fs[1];
      A.Line := Integer(ToInt(Fs[2]));
      A.Col := Integer(ToInt(Fs[3]));
      SetLength(Cur.Attributes, Length(Cur.Attributes) + 1);
      Cur.Attributes[Length(Cur.Attributes) - 1] := A;
    end
    else if Fs[0] = 'arg' then
    begin
      Arg.Kind := Fs[1];
      Arg.Text := Fs[2];
      SetLength(A.Args, Length(A.Args) + 1);
      A.Args[Length(A.Args) - 1] := Arg;
    end
    else if Fs[0] = 'known' then
    begin
      SetLength(Known, Length(Known) + 1);
      Known[Length(Known) - 1].Name := LowerStr(Fs[1]);
      Known[Length(Known) - 1].Kind := Fs[2];
      Known[Length(Known) - 1].Target := Fs[3];
      Known[Length(Known) - 1].Attrs := Fs[4];
    end
    else if Fs[0] = 'generated' then
    begin
      G := TGeneratedMember.Create;
      G.Generator := Fs[1];
      G.Kind := Fs[2];
      G.Name := Fs[3];
      G.Text := Fs[4];
      SetLength(T.Generated, Length(T.Generated) + 1);
      T.Generated[Length(T.Generated) - 1] := G;
    end
    else if Fs[0] = 'endtype' then
    begin
      WriteLn('type'#9, Escape(T.Name), #9, Escape(T.Kind));
      Gen(T, W);
    end;
  end;
end;

end.
