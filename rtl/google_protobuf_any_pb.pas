{ Made by p3proto from google/protobuf/any.proto: change that file, not this one. }
unit google_protobuf_any_pb;

{$H+}

interface

uses protobuf;

type
  TAny = class;

  // A message of any type, with the name of its type.
  TAny = class(TProtoMessage)
  public
    // What comes after its last "/" is the full name of the message, as in
    // "type.googleapis.com/google.rpc.Status".
    TypeUrl: string;
    // The message, encoded.
    Value: string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

implementation

{ TAny }

class function TAny.ProtoName: string;
begin
  Result := 'google.protobuf.Any';
end;

procedure TAny.Clear;
begin
  inherited Clear;
  TypeUrl := '';
  Value := '';
end;

procedure TAny.WriteTo(AWriter: TProtoWriter);
begin
  if TypeUrl <> '' then
    AWriter.WriteString(1, TypeUrl);
  if Value <> '' then
    AWriter.WriteBytes(2, Value);
  AWriter.Add(UnknownFields);
end;

procedure TAny.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: TypeUrl := AReader.AsString;
      18: Value := AReader.AsBytes;
    else
      KeepUnknown(AReader);
    end;
end;

end.
