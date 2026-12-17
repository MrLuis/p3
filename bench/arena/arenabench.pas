{ New/Dispose against unit arena's TArena: build a list of N nodes, walk it,
  free it (Dispose each node, or one Reset), in ns per node. }
program arenabench;
uses SysUtils, arena;

type
  PSmall = ^TSmall;
  TSmall = record Next: PSmall; Value: Int64; Extra: Int64; end;
  PBig = ^TBig;
  TBig = record Next: PBig; Value: Int64; Extra: array[0..29] of Int64; end;

var
  Check: Int64 = 0;

generic procedure Run<P>(const Name: string; N, Rounds: Integer);
var
  Mode, R, I: Integer;
  Head, Node, Nx: P;
  A: TArena;
  T0: QWord;
  Ns: array[0..1] of Double;
begin
  for Mode := 0 to 1 do
  begin
    A := TArena.Create;
    T0 := GetTickCount64;
    for R := 1 to Rounds do
    begin
      Head := nil;
      for I := 1 to N do
      begin
        if Mode = 0 then
          New(Node)
        else
          Node := specialize ArenaNew<P>(A);
        Node^.Value := I;
        Node^.Next := Head;
        Head := Node;
      end;
      Node := Head;
      while Node <> nil do
      begin
        Check := Check + Node^.Value;
        Node := Node^.Next;
      end;
      if Mode = 0 then
        while Head <> nil do
        begin
          Nx := Head^.Next;
          Dispose(Head);
          Head := Nx;
        end
      else
        A.Reset;
    end;
    Ns[Mode] := (GetTickCount64 - T0) * 1.0e6 / (Int64(N) * Rounds);
    A.Free;
  end;
  WriteLn(Format('%-28s new %6.1f   arena %6.1f ns/node', [Name, Ns[0], Ns[1]]));
end;

begin
  specialize Run<PSmall>('24 B, 100 nodes x 200000', 100, 200000);
  specialize Run<PSmall>('24 B, 10000 nodes x 2000', 10000, 2000);
  specialize Run<PSmall>('24 B, 1000000 nodes x 20', 1000000, 20);
  specialize Run<PBig>('256 B, 100 nodes x 100000', 100, 100000);
  specialize Run<PBig>('256 B, 100000 nodes x 50', 100000, 50);
  WriteLn('check ', Check);
end.
