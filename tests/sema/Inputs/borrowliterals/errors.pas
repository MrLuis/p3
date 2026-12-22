{$H+}
program errors;
type
  TBox = class
    V: Integer;
  end;
  TArr = array of TBox;
  TRec = record
    B: TBox;
    N: Integer;
  end;

var
  GA: TArr;
  GR: TRec;
  GT: (TBox, Integer);

procedure InArray(borrowed B: TBox);
begin
  GA := [B];
end;

procedure InArrayViaLocal(borrowed B: TBox);
var A: TArr;
begin
  A := [B];
  GA := A;
end;

procedure InTuple(borrowed B: TBox);
begin
  GT := (B, 1);
end;

procedure InWithCopy(borrowed B: TBox);
begin
  GR := GR with (B: B);
end;

procedure Fine(borrowed B: TBox);
var A: TArr; R: TRec;
begin
  A := [B];
  Write(Length(A));
  R := R with (B: B);
  Write(R.N);
end;

begin
end.
