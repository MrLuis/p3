{ Made by p3proto from google/protobuf/duration.proto: change that file, not this one. }
unit google_protobuf_duration_pb;

{$H+}

interface

uses protobuf;

type
  TDuration = class;

  // A span of time, that may be negative.
  TDuration = class(TProtoMessage)
  public
    Seconds: Int64;
    // From -999999999 to 999999999, with the sign of seconds.
    Nanos: Integer;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

implementation

{ TDuration }

class function TDuration.ProtoName: string;
begin
  Result := 'google.protobuf.Duration';
end;

procedure TDuration.Clear;
begin
  inherited Clear;
  Seconds := 0;
  Nanos := 0;
end;

procedure TDuration.WriteTo(AWriter: TProtoWriter);
begin
  if Seconds <> 0 then
    AWriter.WriteInt64(1, Seconds);
  if Nanos <> 0 then
    AWriter.WriteInt32(2, Nanos);
  AWriter.Add(UnknownFields);
end;

procedure TDuration.MergeFrom(AReader: TProtoReader);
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
