program bad;
{$H+}
{$modeswitch advancedrecords}
uses json;
type
  TSecret = record
    X: Integer;
  end;

  [Json]
  TBad = partial record
    Ok: Integer;
    P: Pointer;
    Fixed: array[1..3] of Integer;
    Hush: TSecret;
    [Skip] Hidden: Pointer;
  end;
begin
end.
