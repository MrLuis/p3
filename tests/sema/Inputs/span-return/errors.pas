program errors;
{$H+}
uses sysutils;

type
  TText = specialize TReadOnlySpan<Char>;
  TBytes = specialize TSpan<Byte>;
  TBuf = class
    Data: array of Byte;
    function Part(Lo, Hi: Integer): TBytes;
  end;

function TBuf.Part(Lo, Hi: Integer): TBytes;
begin
  Result := Data[Lo..Hi];                    // fine: the object's data
end;

function NoSource: TText;                    // nothing to view
begin
end;

function ByValue(S: string): TText;          // a by-value string is not a source
begin
end;

function OfLocal(const S: string): TText;
var
  L: string;
begin
  L := S + '!';
  Result := L[1..2];                         // a local string
end;

function OfValue(S: string; const T: string): TText;
begin
  Result := S[1..2];                         // a by-value parameter
end;

function OfTemp(const S: string): TText;
begin
  Result := (S + 'x')[1..2];                 // a temporary
end;

function ViaLocal(const S: string): TText;
var
  T: TText;
begin
  T := S[1..2];
  Result := T;                               // fine: T views S
end;

function ViaBad(const S: string): TText;
var
  L: string;
  T: TText;
begin
  L := 'abc';
  T := L[1..2];
  Result := T;                               // T views a local
end;

function Pick(const A, B: string): TText;
begin
  Result := A[1..1];
end;

function ChainTemp(const S: string): TText;
begin
  Result := Pick(S, S + 'x');                // a temporary argument
end;

function ExitLocal(const S: string): TText;
var
  L: string;
begin
  L := S;
  Exit(L[1..1]);
end;

procedure Keep(const S: string; var Out: TText);
var
  L: string;
begin
  L := 'x';
  Out := S[1..1];                            // fine
  Out := L[1..1];                            // a local
end;

procedure UseTemp;
var
  T: TText;
begin
  T := Pick('a', IntToStr(1));               // a temporary kept in a variable
  WriteLn(High(T));
end;

procedure Fine(const S: string);
var
  T: TText;
begin
  T := Pick(S, S);                           // fine
  T := Pick('a', 'b');                       // fine
  WriteLn(High(T), High(Pick(S, IntToStr(2))));   // fine: used within the statement
end;

begin
end.
