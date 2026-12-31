{ Made by p3proto from google/protobuf/wrappers.proto: change that file, not this one. }
unit google_protobuf_wrappers_pb;

{$H+}

interface

uses protobuf;

type
  TDoubleValue = class;
  TFloatValue = class;
  TInt64Value = class;
  TUInt64Value = class;
  TInt32Value = class;
  TUInt32Value = class;
  TBoolValue = class;
  TStringValue = class;
  TBytesValue = class;

  // A value that may be absent, from before proto3 had "optional".
  TDoubleValue = class(TProtoMessage)
  public
    Value: Double;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TFloatValue = class(TProtoMessage)
  public
    Value: Single;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TInt64Value = class(TProtoMessage)
  public
    Value: Int64;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TUInt64Value = class(TProtoMessage)
  public
    Value: QWord;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TInt32Value = class(TProtoMessage)
  public
    Value: Integer;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TUInt32Value = class(TProtoMessage)
  public
    Value: Cardinal;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TBoolValue = class(TProtoMessage)
  public
    Value: Boolean;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TStringValue = class(TProtoMessage)
  public
    Value: string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TBytesValue = class(TProtoMessage)
  public
    Value: string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

implementation

{ TDoubleValue }

class function TDoubleValue.ProtoName: string;
begin
  Result := 'google.protobuf.DoubleValue';
end;

procedure TDoubleValue.Clear;
begin
  inherited Clear;
  Value := 0;
end;

procedure TDoubleValue.WriteTo(AWriter: TProtoWriter);
begin
  if DoubleToBits(Value) <> 0 then
    AWriter.WriteDouble(1, Value);
  AWriter.Add(UnknownFields);
end;

procedure TDoubleValue.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      9: Value := AReader.AsDouble;
    else
      KeepUnknown(AReader);
    end;
end;

{ TFloatValue }

class function TFloatValue.ProtoName: string;
begin
  Result := 'google.protobuf.FloatValue';
end;

procedure TFloatValue.Clear;
begin
  inherited Clear;
  Value := 0;
end;

procedure TFloatValue.WriteTo(AWriter: TProtoWriter);
begin
  if not ProtoFloatIsZero(Value) then
    AWriter.WriteFloat(1, Value);
  AWriter.Add(UnknownFields);
end;

procedure TFloatValue.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      13: Value := AReader.AsFloat;
    else
      KeepUnknown(AReader);
    end;
end;

{ TInt64Value }

class function TInt64Value.ProtoName: string;
begin
  Result := 'google.protobuf.Int64Value';
end;

procedure TInt64Value.Clear;
begin
  inherited Clear;
  Value := 0;
end;

procedure TInt64Value.WriteTo(AWriter: TProtoWriter);
begin
  if Value <> 0 then
    AWriter.WriteInt64(1, Value);
  AWriter.Add(UnknownFields);
end;

procedure TInt64Value.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Value := AReader.AsInt64;
    else
      KeepUnknown(AReader);
    end;
end;

{ TUInt64Value }

class function TUInt64Value.ProtoName: string;
begin
  Result := 'google.protobuf.UInt64Value';
end;

procedure TUInt64Value.Clear;
begin
  inherited Clear;
  Value := 0;
end;

procedure TUInt64Value.WriteTo(AWriter: TProtoWriter);
begin
  if Value <> 0 then
    AWriter.WriteUInt64(1, Value);
  AWriter.Add(UnknownFields);
end;

procedure TUInt64Value.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Value := AReader.AsUInt64;
    else
      KeepUnknown(AReader);
    end;
end;

{ TInt32Value }

class function TInt32Value.ProtoName: string;
begin
  Result := 'google.protobuf.Int32Value';
end;

procedure TInt32Value.Clear;
begin
  inherited Clear;
  Value := 0;
end;

procedure TInt32Value.WriteTo(AWriter: TProtoWriter);
begin
  if Value <> 0 then
    AWriter.WriteInt32(1, Value);
  AWriter.Add(UnknownFields);
end;

procedure TInt32Value.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Value := AReader.AsInt32;
    else
      KeepUnknown(AReader);
    end;
end;

{ TUInt32Value }

class function TUInt32Value.ProtoName: string;
begin
  Result := 'google.protobuf.UInt32Value';
end;

procedure TUInt32Value.Clear;
begin
  inherited Clear;
  Value := 0;
end;

procedure TUInt32Value.WriteTo(AWriter: TProtoWriter);
begin
  if Value <> 0 then
    AWriter.WriteUInt32(1, Value);
  AWriter.Add(UnknownFields);
end;

procedure TUInt32Value.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Value := AReader.AsUInt32;
    else
      KeepUnknown(AReader);
    end;
end;

{ TBoolValue }

class function TBoolValue.ProtoName: string;
begin
  Result := 'google.protobuf.BoolValue';
end;

procedure TBoolValue.Clear;
begin
  inherited Clear;
  Value := false;
end;

procedure TBoolValue.WriteTo(AWriter: TProtoWriter);
begin
  if Value then
    AWriter.WriteBool(1, Value);
  AWriter.Add(UnknownFields);
end;

procedure TBoolValue.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Value := AReader.AsBool;
    else
      KeepUnknown(AReader);
    end;
end;

{ TStringValue }

class function TStringValue.ProtoName: string;
begin
  Result := 'google.protobuf.StringValue';
end;

procedure TStringValue.Clear;
begin
  inherited Clear;
  Value := '';
end;

procedure TStringValue.WriteTo(AWriter: TProtoWriter);
begin
  if Value <> '' then
    AWriter.WriteString(1, Value);
  AWriter.Add(UnknownFields);
end;

procedure TStringValue.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Value := AReader.AsString;
    else
      KeepUnknown(AReader);
    end;
end;

{ TBytesValue }

class function TBytesValue.ProtoName: string;
begin
  Result := 'google.protobuf.BytesValue';
end;

procedure TBytesValue.Clear;
begin
  inherited Clear;
  Value := '';
end;

procedure TBytesValue.WriteTo(AWriter: TProtoWriter);
begin
  if Value <> '' then
    AWriter.WriteBytes(1, Value);
  AWriter.Add(UnknownFields);
end;

procedure TBytesValue.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Value := AReader.AsBytes;
    else
      KeepUnknown(AReader);
    end;
end;

end.
