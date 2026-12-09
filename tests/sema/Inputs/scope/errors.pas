program errors;
uses sysutils;

type
  TProc = reference to procedure;
  TBox = class
    N: Integer;
  end;
  TRec = record
    X: Integer;
  end;

var
  GBox: TBox;
  GProc: TProc;

procedure Bad1(borrowed B: TBox);
begin
  GBox := B;                       // stored in a global
end;

function Bad2(borrowed B: TBox): TBox;
begin
  Result := B;                     // returned
end;

function Bad3(borrowed B: TBox): TBox;
begin
  Exit(B);                         // returned
end;

procedure Bad4(const scope F: TProc);
begin
  GProc := F;                      // kept
end;

procedure Bad5(const scope F: TProc);
var
  L: TProc;
begin
  L := F;                          // copied: its frame is not counted
end;

procedure Bad6(const scope F: TProc);
begin
  var L: TProc := F;               // copied
end;

procedure Keep(F: TProc);
begin
  GProc := F;
end;

procedure Bad7(const scope F: TProc);
begin
  Keep(F);                         // passed on to a parameter that keeps it
end;

procedure Bad8(borrowed B: TBox);
begin
  GProc := procedure[B] => WriteLn(B.N);   // a closure keeps a copy
end;

procedure Bad8b(borrowed B: TBox);
begin
  GProc := procedure => WriteLn(B.N);      // a closure keeps its frame
end;

procedure Bad9(borrowed R: TRec);  // not a reference
begin
end;

procedure Bad10(scope F: TProc);   // not const
begin
end;

procedure Bad11(const scope N: Integer);  // not a closure
begin
end;

procedure Bad12(borrowed var B: TBox);   // var
begin
end;

procedure Fine(borrowed B: TBox; const scope F: TProc);
var
  Local: TBox;
begin
  Local := B;
  F;
  Inc(Local.N);
end;

begin
end.
