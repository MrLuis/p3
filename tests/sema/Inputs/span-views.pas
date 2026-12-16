program spanviews;
{$H+}
type
  TInts = array of Integer;
  TObj = class
    Buf: TInts;
    function Part: specialize TSpan<Integer>; views Self;
    function Pick(const Other: specialize TSpan<Integer>): specialize TSpan<Integer>; views Other;
  end;

function TObj.Part: specialize TSpan<Integer>;
begin
  Result := Buf[0..1];
end;

function TObj.Pick(const Other: specialize TSpan<Integer>): specialize TSpan<Integer>; views Other;
begin
  Result := Other;
end;

{ names the parameter the result views }
function Header(const Line, Sep: string): specialize TReadOnlySpan<Char>; views Line;
begin
  Result := Line[1..2];
end;

function Both(const A, B: string): specialize TReadOnlySpan<Char>;
begin
  Result := A[1..1];
end;

function WrongOne(const Line, Sep: string): specialize TReadOnlySpan<Char>; views Line;
begin
  Result := Sep[1..2];
end;

function ThroughLocal(const Line, Sep: string): specialize TReadOnlySpan<Char>; views Line;
var
  t: specialize TReadOnlySpan<Char>;
begin
  t := Line[1..1];
  t := Sep[1..1];
  Result := t;
end;

function NoSuch(const Line: string): specialize TReadOnlySpan<Char>; views Nope;
begin
  Result := Line[1..2];
end;

function ByValue(Line: string; const Other: string): specialize TReadOnlySpan<Char>; views Line;
begin
  Result := Other[1..1];
end;

function NotASpan(const Line: string): Integer; views Line;
begin
  Result := 1;
end;

function Fwd(const A, B: string): specialize TReadOnlySpan<Char>; views A; forward;

{ the implementation does not repeat the clause: error }
function Fwd(const A, B: string): specialize TReadOnlySpan<Char>;
begin
  Result := A[1..1];
end;

{ a temporary for a parameter the result does not view: fine }
procedure Use(const S: string);
var
  k: specialize TReadOnlySpan<Char>;
begin
  k := Header(S, S + 'x');
  WriteLn(k[0]);
end;

{ a temporary for the one it views: error, as before }
procedure UseBad(const S: string);
var
  k: specialize TReadOnlySpan<Char>;
begin
  k := Header(S + 'x', S);
  WriteLn(k[0]);
end;

{ with no clause: all the source parameters, as before }
procedure UseAll(const S: string);
var
  k: specialize TReadOnlySpan<Char>;
begin
  k := Both(S, S + 'x');
  WriteLn(k[0]);
end;

{ the span of a copied span, and of a local object that its routine frees }
function Copy1(const S: specialize TSpan<Integer>): specialize TSpan<Integer>;
var
  t: specialize TSpan<Integer>;
begin
  t := S;
  Result := t;
end;

function FromOwned(const S: specialize TSpan<Integer>): specialize TSpan<Integer>;
var
  o: TObj owned;
begin
  o := TObj.Create;
  SetLength(o.Buf, 3);
  Result := o.Buf[0..1];
end;

procedure StaleCopy;
var
  a: TInts;
  s, t: specialize TSpan<Integer>;
begin
  SetLength(a, 8);
  s := a[0..3];
  t := s;
  SetLength(a, 100);
  WriteLn(t[0]);
end;

begin
  Use('abc'); UseBad('abc'); UseAll('abc'); StaleCopy;
end.
