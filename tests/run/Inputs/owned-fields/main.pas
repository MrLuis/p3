program main;
uses doc;

type
  TReport = class(TDocument)
    Footer: TPart owned;
    constructor Create;
  end;

constructor TReport.Create;
begin
  inherited Create;
  Footer := TPart.Create('footer');
end;

var
  D: TDocument;
  R: TReport;
begin
  D := TDocument.Create;
  D.Free;
  R := TReport.Create;
  R.Free;
  writeln('done');
end.
