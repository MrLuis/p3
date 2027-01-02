program bitsbuiltinserrors;
type
  TFoo = class end;
  TFooClass = class of TFoo;
var
  q: qword; r: real; s: string; i: longint; c: char; o: TFoo; k: TFooClass; p: pointer;
begin
  q := PointerAddress(p);
  q := PointerAddress(i);
  q := PointerAddress(o);
  q := PointerAddress(k);
  q := PointerAddress(nil);
  q := PointerAddress(p, p);
  q := PointerAddress(Pointer(o));
  q := DoubleToBits(i);
  q := DoubleToBits(s);
  q := DoubleToBits;
  r := BitsToDouble(q);
  r := BitsToDouble(r);
  r := BitsToDouble(1, 2, 3);
  s := SpanToString(s);
  s := SpanToString('a');
  s := SpanToString(c);
  s := SpanToString(i);
  s := SpanToString(s, 1);
end.
