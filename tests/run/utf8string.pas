{ UTF8String and RawByteString: types of their own, made of AnsiString's
  characters with a code page (AnsiString(65001) and AnsiString($FFFF)). What
  overloads they pick, the type of a join, and the string routines. The output
  is identical to Free Pascal 3.2.2's (fpc -Mobjfpc).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/utf8string.expected
  RUN: %p3 --mode=objfpc -O2 -g %s -o %t.O2
  RUN: %t.O2 | diff - %S/utf8string.expected
}
program utf8str;
{$H+}
uses SysUtils;

type
  TMyUTF8 = type AnsiString(CP_UTF8); { one type with UTF8String }
  TMyRaw = type AnsiString($FFFF);
  TMyAnsi = type AnsiString(0);
  TRec = record
    U: UTF8String;
    R: RawByteString;
    N: integer;
  end;
  TFoo = class
  private
    FName: UTF8String;
  public
    function Add(const S: UTF8String): RawByteString;
    property Name: UTF8String read FName write FName;
  end;

const
  Greeting: UTF8String = 'hello';
  Raws: array[0..1] of RawByteString = ('one', 'two');

procedure Three(const S: AnsiString); overload; begin Write('ansi '); end;
procedure Three(const S: UTF8String); overload; begin Write('utf8 '); end;
procedure Three(const S: RawByteString); overload; begin Write('raw '); end;

procedure UR(const S: UTF8String); overload; begin Write('utf8 '); end;
procedure UR(const S: RawByteString); overload; begin Write('raw '); end;

procedure AR(const S: AnsiString); overload; begin Write('ansi '); end;
procedure AR(const S: RawByteString); overload; begin Write('raw '); end;

procedure SU(const S: ShortString); overload; begin Write('short '); end;
procedure SU(const S: UTF8String); overload; begin Write('utf8 '); end;

procedure SA(const S: ShortString); overload; begin Write('short '); end;
procedure SA(const S: AnsiString); overload; begin Write('ansi '); end;

procedure SR(const S: ShortString); overload; begin Write('short '); end;
procedure SR(const S: RawByteString); overload; begin Write('raw '); end;

procedure AU(const S: AnsiString); overload; begin Write('ansi '); end;
procedure AU(const S: UTF8String); overload; begin Write('utf8 '); end;

procedure Shout(var S: UTF8String);
begin
  S := S + '!';
end;

procedure RawVar(var S: RawByteString);
begin
  S := S + '?';
end;

procedure AnsiVar(var S: AnsiString);
begin
  S := S + '.';
end;

function TFoo.Add(const S: UTF8String): RawByteString;
begin
  FName := FName + S;
  Add := FName;
end;

procedure Args(const A: array of const);
var
  I: integer;
begin
  for I := 0 to High(A) do
    Write(A[I].VType, ' ', AnsiString(A[I].VAnsiString), ' ');
  WriteLn;
end;

var
  A, B: AnsiString;
  U, U2: UTF8String;
  R: RawByteString;
  M: TMyUTF8;
  MR: TMyRaw;
  MA: TMyAnsi;
  H: string[9];
  C: char;
  Rec: TRec;
  List: array of UTF8String;
  P: PAnsiChar;
  PU: PUTF8String;
  PR: PRawByteString;
  Foo: TFoo;
  I: integer;
begin
  { overloads: the exact type, else raw, UTF-8, ansi, short, in this order }
  Three(A); Three(U); Three(R); Three(H); WriteLn;
  UR(A); UR(H); UR(U); UR(R); WriteLn;
  AR(U); AR(H); WriteLn;
  SU(A); SU(R); SU(U); SU(H); SU('x'); WriteLn;
  SA(U); SA(R); WriteLn;
  SR(A); SR(U); WriteLn;
  AU(H); WriteLn;

  { the type of a join }
  Three(A + U); Three(U + A); Three(U + U); Three(U + 'x'); Three('x' + U);
  Three(R + U); Three(U + R); Three(R + A); Three(A + R); Three(R + R); WriteLn;
  Three(R + 'xy'); Three(H + R); Three(R + H); Three(H + U); Three(U + H);
  Three(C + R); Three(R + C); Three(A + R + U); Three(A + A); WriteLn;
  Three(Copy(U, 1, 1)); Three(Copy(R, 1, 1)); Three(Copy(A, 1, 1));
  Three(Concat(A, U)); Three(Concat(R, A)); Three(Concat(A, R)); WriteLn;

  { the bytes stay as they are, whatever the type }
  B := 'h'#$C3#$A9;
  A := B + '';
  U := A; R := U; B := R;
  WriteLn(Length(U), ' ', Length(R), ' ', B = A, ' ', U = A, ' ', Ord(U[2]), ' ', Ord(R[3]));
  H := U; U2 := H; C := 'c'; R := C;
  WriteLn(Length(H), ' ', U2 = U, ' ', R, ' ', U2 > R);

  { the same type under another name }
  M := 'abc'; Shout(M); WriteLn(M);
  MR := 'abc'; RawVar(MR); WriteLn(MR);
  MA := 'abc'; AnsiVar(MA); WriteLn(MA);

  { records, arrays, constants, pointers, classes }
  Rec.U := 'rec'; Rec.R := Rec.U + Greeting; Rec.N := Length(Rec.R);
  WriteLn(Rec.U, ' ', Rec.R, ' ', Rec.N, ' ', Raws[0], Raws[1]);
  SetLength(List, 3);
  List[0] := 'x'; List[1] := List[0] + Rec.U; List[2] := List[1];
  List[1] := '';
  for U in List do Write('[', U, ']');
  WriteLn;
  U := 'pointer'; R := U;
  P := PAnsiChar(U); PU := @U; PR := @R;
  PU^ := PU^ + 's'; PR^ := PR^ + 'z';
  WriteLn(PU^, ' ', PR^, ' ', R, ' ', SizeOf(UTF8String) = SizeOf(Pointer));
  P := PAnsiChar(R); U := P; WriteLn(U, ' ', UTF8String(P), ' ', RawByteString(U)[2], AnsiString(U)[1]);
  Foo := TFoo.Create;
  Foo.Name := 'a'; A := Foo.Add('b'); WriteLn(A, Foo.Name); Foo.Free;

  { the string routines }
  U := 'abc'; SetLength(U, 5); U[4] := 'd'; U[5] := 'e';
  Insert('zz', U, 2); Delete(U, 1, 1);
  WriteLn(U, ' ', Pos('c', U), ' ', UpperCase(U), ' ', U:8, '|', Copy(U, 2, 3));
  U := IntToStr(42); I := StrToInt(U);
  WriteLn(I, ' ', Format('%s-%d', [U, I]));
  case U of
    '41': WriteLn('no');
    '42': WriteLn('yes');
  end;
  R := 'cd'; Args([U, R]);
end.
