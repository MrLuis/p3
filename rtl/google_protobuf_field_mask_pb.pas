{ Made by p3proto from google/protobuf/field_mask.proto: change that file, not this one. }
unit google_protobuf_field_mask_pb;

{$H+}

interface

uses protobuf;

type
  TFieldMask = class;

  // Some of the fields of a message.
  TFieldMask = class(TProtoMessage)
  public
    // Their names, those of inner ones after a ".": "address.city".
    Paths: array of string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

implementation

{ TFieldMask }

class function TFieldMask.ProtoName: string;
begin
  Result := 'google.protobuf.FieldMask';
end;

procedure TFieldMask.Clear;
begin
  inherited Clear;
  Paths := nil;
end;

procedure TFieldMask.WriteTo(AWriter: TProtoWriter);
var
  LIndex: Integer;
begin
  for LIndex := 0 to High(Paths) do
    AWriter.WriteString(1, Paths[LIndex]);
  AWriter.Add(UnknownFields);
end;

procedure TFieldMask.MergeFrom(AReader: TProtoReader);
var
  LCount: Integer;
begin
  while AReader.Next do
    case AReader.Tag of
      10:
        begin
          LCount := Length(Paths);
          SetLength(Paths, LCount + 1);
          Paths[LCount] := AReader.AsString;
        end;
    else
      KeepUnknown(AReader);
    end;
end;

end.
