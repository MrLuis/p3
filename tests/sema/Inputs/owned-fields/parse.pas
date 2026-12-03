program parse;
type
  TC = class end;
  TR = record
    X: TC owned;
  end;
  TP = class
    class var CV: TC owned;
  end;
begin
end.
