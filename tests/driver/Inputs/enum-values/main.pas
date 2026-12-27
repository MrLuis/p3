program main;
uses kinds;
type
  TIntBox = specialize TBox<longint>;
var
  K: TKind;
  B: TIntBox;
  S: TKinds;
begin
  K := kNone;
  writeln(K, ' ', KindName(K), ' ', KindName(kB), ' ', Ord(kB), ' ', Ord(kC), ' ',
          Ord(THolder.TIn.inB));
  B := TIntBox.Create;
  B.State := TIntBox.TState.stOn;
  writeln(B.State, ' ', Ord(B.State));
  B.Free;
  S := [sB];
  writeln(sA in S, ' ', sB in S);
end.
