{ Made by p3proto from google/protobuf/struct.proto: change that file, not this one. }
unit google_protobuf_struct_pb;

{$H+}

interface

uses protobuf;

type
  TStruct = class;
  TStruct_FieldsEntry = class;
  TValue = class;
  TListValue = class;
  // The null of JSON.
  TNullValue = Integer;

  // Data whose shape is not known beforehand: an object of JSON.
  TStruct = class(TProtoMessage)
  public
    Fields: array of TStruct_FieldsEntry owned;
    { the place in Fields of the entry with this key, or -1 }
    function FindFields(const AKey: string): Integer;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TStruct_FieldsEntry = class(TProtoMessage)
  public
    Key: string;
    Value: TValue owned;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  // A value of JSON. One of the kinds has to be there.
  TValue = class(TProtoMessage)
  private
    FKindCase: Integer;
    FNullValue: TNullValue;
    FNumberValue: Double;
    FStringValue: string;
    FBoolValue: Boolean;
    FStructValue: TStruct owned;
    FListValue: TListValue owned;
    procedure SetNullValue(const AValue: TNullValue);
    procedure SetNumberValue(const AValue: Double);
    procedure SetStringValue(const AValue: string);
    procedure SetBoolValue(const AValue: Boolean);
    procedure SetStructValue(AValue: TStruct);
    procedure SetListValue(AValue: TListValue);
  public
    property NullValue: TNullValue read FNullValue write SetNullValue;
    // Not NaN or infinite, which JSON does not have.
    property NumberValue: Double read FNumberValue write SetNumberValue;
    property StringValue: string read FStringValue write SetStringValue;
    property BoolValue: Boolean read FBoolValue write SetBoolValue;
    property StructValue: TStruct read FStructValue write SetStructValue;
    property ListValue: TListValue read FListValue write SetListValue;
    { which one there is: Value_Kind_... }
    property KindCase: Integer read FKindCase;
    procedure ClearKind;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  // An array of JSON.
  TListValue = class(TProtoMessage)
  public
    Values: array of TValue owned;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

const
  { TNullValue }
  NULL_VALUE = 0;

const
  { TValue.KindCase }
  Value_Kind_None = 0;
  Value_Kind_NullValue = 1;
  Value_Kind_NumberValue = 2;
  Value_Kind_StringValue = 3;
  Value_Kind_BoolValue = 4;
  Value_Kind_StructValue = 5;
  Value_Kind_ListValue = 6;

implementation

{ TStruct }

function TStruct.FindFields(const AKey: string): Integer;
begin
  Result := High(Fields);
  while (Result >= 0) and (Fields[Result].Key <> AKey) do
    Result := Result - 1;
end;

class function TStruct.ProtoName: string;
begin
  Result := 'google.protobuf.Struct';
end;

procedure TStruct.Clear;
begin
  inherited Clear;
  SetLength(Fields, 0);
end;

procedure TStruct.WriteTo(AWriter: TProtoWriter);
var
  LIndex: Integer;
begin
  for LIndex := 0 to High(Fields) do
    AWriter.WriteMessage(1, Fields[LIndex]);
  AWriter.Add(UnknownFields);
end;

procedure TStruct.MergeFrom(AReader: TProtoReader);
var
  LCount: Integer;
begin
  while AReader.Next do
    case AReader.Tag of
      10:
        begin
          LCount := Length(Fields);
          SetLength(Fields, LCount + 1);
          Fields[LCount] := TStruct_FieldsEntry.Create;
          AReader.ReadMessage(Fields[LCount]);
        end;
    else
      KeepUnknown(AReader);
    end;
end;

{ TStruct_FieldsEntry }

class function TStruct_FieldsEntry.ProtoName: string;
begin
  Result := 'google.protobuf.Struct.FieldsEntry';
end;

procedure TStruct_FieldsEntry.Clear;
begin
  inherited Clear;
  Key := '';
  Value := nil;
end;

procedure TStruct_FieldsEntry.WriteTo(AWriter: TProtoWriter);
begin
  AWriter.WriteString(1, Key);
  AWriter.WriteMessage(2, Value);
  AWriter.Add(UnknownFields);
end;

procedure TStruct_FieldsEntry.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Key := AReader.AsString;
      18:
        begin
          if Value = nil then
            Value := TValue.Create;
          AReader.ReadMessage(Value);
        end;
    else
      KeepUnknown(AReader);
    end;
end;

{ TValue }

procedure TValue.SetNullValue(const AValue: TNullValue);
begin
  if FKindCase <> 1 then
    ClearKind;
  FNullValue := AValue;
  FKindCase := 1;
end;

procedure TValue.SetNumberValue(const AValue: Double);
begin
  if FKindCase <> 2 then
    ClearKind;
  FNumberValue := AValue;
  FKindCase := 2;
end;

procedure TValue.SetStringValue(const AValue: string);
begin
  if FKindCase <> 3 then
    ClearKind;
  FStringValue := AValue;
  FKindCase := 3;
end;

procedure TValue.SetBoolValue(const AValue: Boolean);
begin
  if FKindCase <> 4 then
    ClearKind;
  FBoolValue := AValue;
  FKindCase := 4;
end;

procedure TValue.SetStructValue(AValue: TStruct);
begin
  if AValue = FStructValue then
    exit;
  ClearKind;
  FStructValue := AValue;
  if AValue <> nil then
    FKindCase := 5;
end;

procedure TValue.SetListValue(AValue: TListValue);
begin
  if AValue = FListValue then
    exit;
  ClearKind;
  FListValue := AValue;
  if AValue <> nil then
    FKindCase := 6;
end;

procedure TValue.ClearKind;
begin
  case FKindCase of
    1: FNullValue := 0;
    2: FNumberValue := 0;
    3: FStringValue := '';
    4: FBoolValue := false;
    5: FStructValue := nil;
    6: FListValue := nil;
  end;
  FKindCase := 0;
end;

class function TValue.ProtoName: string;
begin
  Result := 'google.protobuf.Value';
end;

procedure TValue.Clear;
begin
  inherited Clear;
  ClearKind;
end;

procedure TValue.WriteTo(AWriter: TProtoWriter);
begin
  if FKindCase = 1 then
    AWriter.WriteInt32(1, FNullValue);
  if FKindCase = 2 then
    AWriter.WriteDouble(2, FNumberValue);
  if FKindCase = 3 then
    AWriter.WriteString(3, FStringValue);
  if FKindCase = 4 then
    AWriter.WriteBool(4, FBoolValue);
  if FKindCase = 5 then
    AWriter.WriteMessage(5, FStructValue);
  if FKindCase = 6 then
    AWriter.WriteMessage(6, FListValue);
  AWriter.Add(UnknownFields);
end;

procedure TValue.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: NullValue := AReader.AsInt32;
      17: NumberValue := AReader.AsDouble;
      26: StringValue := AReader.AsString;
      32: BoolValue := AReader.AsBool;
      42:
        begin
          if StructValue = nil then
            StructValue := TStruct.Create;
          AReader.ReadMessage(StructValue);
        end;
      50:
        begin
          if ListValue = nil then
            ListValue := TListValue.Create;
          AReader.ReadMessage(ListValue);
        end;
    else
      KeepUnknown(AReader);
    end;
end;

{ TListValue }

class function TListValue.ProtoName: string;
begin
  Result := 'google.protobuf.ListValue';
end;

procedure TListValue.Clear;
begin
  inherited Clear;
  SetLength(Values, 0);
end;

procedure TListValue.WriteTo(AWriter: TProtoWriter);
var
  LIndex: Integer;
begin
  for LIndex := 0 to High(Values) do
    AWriter.WriteMessage(1, Values[LIndex]);
  AWriter.Add(UnknownFields);
end;

procedure TListValue.MergeFrom(AReader: TProtoReader);
var
  LCount: Integer;
begin
  while AReader.Next do
    case AReader.Tag of
      10:
        begin
          LCount := Length(Values);
          SetLength(Values, LCount + 1);
          Values[LCount] := TValue.Create;
          AReader.ReadMessage(Values[LCount]);
        end;
    else
      KeepUnknown(AReader);
    end;
end;

end.
