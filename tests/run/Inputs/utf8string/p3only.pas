program p3only;
{$H+}
{$modeswitch typehelpers}
type
  TTextHelper = type helper for UTF8String
    function Twice: UTF8String;
  end;
  IEcho = interface
    function Echo(const S: RawByteString): UTF8String;
  end;
  TEcho = class(TInterfacedObject, IEcho)
    function Echo(const S: RawByteString): UTF8String;
  end;

function TTextHelper.Twice: UTF8String;
begin
  Result := Self + Self;
end;

function TEcho.Echo(const S: RawByteString): UTF8String;
begin
  Result := S + S;
end;

generic function Same<T>(const A, B: T): boolean;
begin
  Result := A = B;
end;

generic function Last<T>(const A: array of T): T;
begin
  Result := A[High(A)];
end;

procedure Kind(const S: UTF8String); overload; begin Write('utf8 '); end;
procedure Kind(const S: RawByteString); overload; begin Write('raw '); end;
procedure Kind(const S: AnsiString); overload; begin Write('ansi '); end;

var
  A: AnsiString;
  U: UTF8String;
  R: RawByteString;
  E: IEcho;
begin
  A := 'a'; U := 'u'; R := 'r';
  WriteLn(U.Twice, ' ', specialize Same<UTF8String>(U, A));
  { one type for strings of two: as for + }
  Kind(Last([A, U])); Kind(Last([R, A])); Kind(Last([A, R]));
  Kind(if A = 'a' then A else U);
  var L := [U, A];
  Kind(L[1]);
  WriteLn;
  E := TEcho.Create;
  WriteLn(E.Echo(U), ` template ${U}${R}`);
  {$if declared(UTF8String) and declared(RawByteString) and declared(CP_UTF8)}
  Write('declared ');
  {$endif}
  {$if sizeof(UTF8String) = sizeof(pointer)}
  Write('size ');
  {$endif}
  WriteLn(CP_ACP, ' ', CP_UTF8, ' ', CP_NONE);
end.
