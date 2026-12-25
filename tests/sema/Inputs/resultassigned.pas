program resultassigned;
{$H+}
{$modeswitch advancedrecords}
type
  TBytes = array of Byte;
  TFour = array[0..3] of Byte;
  TRec = record
    X: Integer;
    S: string;
  end;
  PInt = ^Integer;

procedure SetVar(var X: Integer); begin X := 1 end;
procedure SetOut(out X: Integer); begin X := 1 end;
procedure SetAny(var X); begin end;
procedure SeeAny(const X); begin end;

{ Each of these may set its result: no warning. }
function Len: TBytes; begin SetLength(Result, 3) end;
function LenS: string; begin SetLength(Result, 3) end;
function ByVar: Integer; begin SetVar(Result) end;
function ByOut: Integer; begin SetOut(Result) end;
function Untyped: Integer; begin SetAny(Result) end;
function Fill: TFour; begin FillChar(Result, 4, 0) end;
function Moved: TFour; var A: TFour; begin A[0] := 1; Move(A, Result, 4) end;
function Incr: Integer; begin Inc(Result) end;
function Ins: string; begin Insert('a', Result, 1) end;
function Made: PInt; begin New(Result) end;
function Got: PInt; begin GetMem(Result, 4) end;
function ReadIt: Integer; begin ReadLn(Result) end;
function Field: TRec; begin SetLength(Result.S, 3) end;
function FieldVar: TRec; begin SetVar(Result.X) end;
function WithSet: TRec; begin with Result do X := 1 end;
function WithVar: TRec; begin with Result do SetVar(X) end;
function Element: TFour; begin Inc(Result[1]) end;
function Addr: Integer; var P: PInt; begin P := @Result; P^ := 1 end;
function Nested: Integer;
  procedure Inner; begin SetVar(Result) end;
begin Inner end;

{ These only read it, or do nothing. }
function Nothing: Integer; begin end;
function Reads: TBytes; begin WriteLn(Length(Result)) end;
function Writes: string; begin Write(Result) end;
function Source: TFour; var A: TFour; begin Move(Result, A, 4) end;
function Sees: Integer; begin SeeAny(Result) end;
function WithOther: Integer;
var R: TRec;
begin
  with R do SetVar(X)
end;
function OtherResult: Integer;
  function Inner: Integer; begin SetVar(Result) end;
begin WriteLn(Inner) end;

begin
end.
