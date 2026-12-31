{ Made by p3proto from google/protobuf/empty.proto: change that file, not this one. }
unit google_protobuf_empty_pb;

{$H+}

interface

uses protobuf;

type
  TEmpty = class;

  // Nothing: for a method that takes or answers nothing.
  TEmpty = class(TProtoMessage)
  public
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

implementation

{ TEmpty }

class function TEmpty.ProtoName: string;
begin
  Result := 'google.protobuf.Empty';
end;

procedure TEmpty.Clear;
begin
  inherited Clear;
end;

procedure TEmpty.WriteTo(AWriter: TProtoWriter);
begin
  AWriter.Add(UnknownFields);
end;

procedure TEmpty.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    KeepUnknown(AReader);
end;

end.
