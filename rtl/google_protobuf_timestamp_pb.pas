{ Made by p3proto from google/protobuf/timestamp.proto: change that file, not this one. }
unit google_protobuf_timestamp_pb;

{$H+}

interface

uses protobuf;

type
  TTimestamp = class;

  // A point in time.
  TTimestamp = class(TProtoMessage)
  public
    // Since 1970-01-01T00:00:00Z, without leap seconds; negative before it.
    Seconds: Int64;
    // From 0 to 999999999, also before 1970: it counts forward.
    Nanos: Integer;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

implementation

{ TTimestamp }

class function TTimestamp.ProtoName: string;
begin
  Result := 'google.protobuf.Timestamp';
end;

procedure TTimestamp.Clear;
begin
  inherited Clear;
  Seconds := 0;
  Nanos := 0;
end;

procedure TTimestamp.WriteTo(AWriter: TProtoWriter);
begin
  if Seconds <> 0 then
    AWriter.WriteInt64(1, Seconds);
  if Nanos <> 0 then
    AWriter.WriteInt32(2, Nanos);
  AWriter.Add(UnknownFields);
end;

procedure TTimestamp.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Seconds := AReader.AsInt64;
      16: Nanos := AReader.AsInt32;
    else
      KeepUnknown(AReader);
    end;
end;

end.
