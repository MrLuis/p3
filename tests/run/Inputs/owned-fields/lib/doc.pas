unit doc;
{$mode objfpc}
interface

type
  TPart = class
    Name: string;
    constructor Create(const N: string);
    destructor Destroy; override;
  end;

  TDocument = class
    Header: TPart owned;
    Body: TPart owned;
    constructor Create;
  end;

implementation

constructor TPart.Create(const N: string);
begin
  Name := N;
  writeln('create ', N);
end;

destructor TPart.Destroy;
begin
  writeln('destroy ', Name);
  inherited;
end;

constructor TDocument.Create;
begin
  Header := TPart.Create('header');
  Body := TPart.Create('body');
end;

end.
