{ Made by p3proto from google/rpc/status.proto: change that file, not this one. }
unit google_rpc_status_pb;

{$H+}

interface

uses protobuf, google_protobuf_any_pb;

type
  TStatus = class;

  // How a call ended, with what gRPC sends in grpc-status-details-bin.
  TStatus = class(TProtoMessage)
  public
    // One of gRPC's status codes.
    Code: Integer;
    // For a developer, in English.
    Message: string;
    // More about the error, in messages that both ends know.
    Details: array of google_protobuf_any_pb.TAny owned;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

implementation

{ TStatus }

class function TStatus.ProtoName: string;
begin
  Result := 'google.rpc.Status';
end;

procedure TStatus.Clear;
begin
  inherited Clear;
  Code := 0;
  Message := '';
  SetLength(Details, 0);
end;

procedure TStatus.WriteTo(AWriter: TProtoWriter);
var
  LIndex: Integer;
begin
  if Code <> 0 then
    AWriter.WriteInt32(1, Code);
  if Message <> '' then
    AWriter.WriteString(2, Message);
  for LIndex := 0 to High(Details) do
    AWriter.WriteMessage(3, Details[LIndex]);
  AWriter.Add(UnknownFields);
end;

procedure TStatus.MergeFrom(AReader: TProtoReader);
var
  LCount: Integer;
begin
  while AReader.Next do
    case AReader.Tag of
      8: Code := AReader.AsInt32;
      18: Message := AReader.AsString;
      26:
        begin
          LCount := Length(Details);
          SetLength(Details, LCount + 1);
          Details[LCount] := google_protobuf_any_pb.TAny.Create;
          AReader.ReadMessage(Details[LCount]);
        end;
    else
      KeepUnknown(AReader);
    end;
end;

end.
