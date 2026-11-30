unit refs;
{ A counted handle for record-refcount.pas: it reports a handle released
  twice, used after its release, or never released. }
{$modeswitch advancedrecords}
interface
type
  { a counted handle: AddRef and Finalize only }
  TRef = record
    h: integer;
    tag: string;
    class operator AddRef(var r: TRef);
    class operator Finalize(var r: TRef);
{$ifdef HASCOPY}
    class operator Copy(constref src: TRef; var dst: TRef);
{$endif}
  end;
  TTracker = record
    class destructor Done;
  end;
function Open: TRef;
function Count(h: integer): integer;
procedure Check(const what: string; const r: TRef);
implementation
var
  Refs: array[1..2000] of integer;
  Last: integer;
{$ifdef HASCOPY}
  Copies: integer;
{$endif}
class operator TRef.AddRef(var r: TRef);
begin
  if r.h = 0 then exit;
  if Refs[r.h] <= 0 then writeln('BUG: AddRef of released ', r.h);
  inc(Refs[r.h]);
end;
{$ifdef HASCOPY}
class operator TRef.Copy(constref src: TRef; var dst: TRef);
begin
  inc(Copies);
  if src.h <> 0 then
  begin
    if Refs[src.h] <= 0 then writeln('BUG: Copy of released ', src.h);
    inc(Refs[src.h]);
  end;
  if dst.h <> 0 then
  begin
    dec(Refs[dst.h]);
    if Refs[dst.h] < 0 then writeln('BUG: Copy released twice ', dst.h);
  end;
  dst.h := src.h;
  dst.tag := src.tag;
end;

{$endif}

class operator TRef.Finalize(var r: TRef);
begin
  if r.h = 0 then exit;
  dec(Refs[r.h]);
  if Refs[r.h] < 0 then writeln('BUG: released twice ', r.h);
end;
class destructor TTracker.Done;
var i, leaked: integer;
begin
  leaked := 0;
  for i := 1 to Last do
    if Refs[i] <> 0 then
    begin
      writeln('LEAK handle ', i, ' refs ', Refs[i]);
      inc(leaked);
    end;
{$ifdef HASCOPY}
  if Copies = 0 then
    writeln('BUG: Copy never called');
{$endif}
  writeln('handles ', Last, ' leaked ', leaked);
end;
function Open: TRef;
begin
  inc(Last);
  Refs[Last] := 1;
  Result.h := Last;
  Result.tag := 'h';
end;
function Count(h: integer): integer;
begin
  Result := Refs[h];
end;
procedure Check(const what: string; const r: TRef);
begin
  if (r.h <> 0) and (Refs[r.h] <= 0) then
    writeln('BUG: use after release in ', what, ' ', r.h);
end;
end.
