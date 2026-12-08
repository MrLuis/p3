program bad;
{$H+}
{$modeswitch advancedrecords}
uses xml;
type
  [Xml]
  TBad = partial record
    Ok: Integer;
    P: Pointer;
    [XmlAttr] Arr: array of Integer;
    [Skip] Hidden: Pointer;
  end;
begin
end.
