program parse;
type
  TC = class end;
  TR = record
    case Integer of
      0: (X: TC owned);
      1: (Y: Integer);
  end;
  TP = class
    class var CV: TC owned;
  end;
begin
end.
