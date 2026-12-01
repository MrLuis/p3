program spanbuiltinserrors;
type
  TWide = array[0..7] of Integer;
  TReals = array[0..7] of Double;
  TSmall = array[0..7] of 0..9;
  TBytes = array[0..7] of Byte;
  TBools = array[0..7] of Boolean;
var
  Wide: TWide;
  Reals: TReals;
  Small: TSmall;
  Bytes: TBytes;
  Bools: TBools;
  S: AnsiString;
  Short: string[8];
  I: Integer;
begin
  SpanFill(Wide, 0);
  SpanFill(Reals, 0);
  SpanFill(Small, 0);
  SpanFill(Bytes, 1.5);
  SpanFill(Bytes, 'ab');
  SpanFill(S, 'x');
  SpanFill(Short, 'x');
  SpanFill(I, 0);
  SpanCopy(Bytes, S);
  SpanCopy(Bytes, Short);
  SpanCopy(Bytes, Wide);
  SpanCopy(Bools, Bytes);
  SpanCopy(I, Bytes)
end.
