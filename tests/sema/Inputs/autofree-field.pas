program autofree_field;
type
  TFoo = class
  end;
  TBox = class
    F: TFoo autofree;
  end;
begin
end.
