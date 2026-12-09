program errors;
uses results;
type
  TIntRes = specialize TResult<longint, string>;
  TCodeRes = specialize TResult<longint, longint>;
  TIntOpt = specialize TOption<longint>;

function Get: TIntRes;
begin
  Result := Ok(1);
end;

function GetOpt: TIntOpt;
begin
  Result := Some(1);
end;

function BadError: TCodeRes;
begin
  Result := Ok(Get()?);
end;

function BadKind: TIntRes;
begin
  Result := Ok(GetOpt()?);
end;

function NotUnion(n: longint): TIntRes;
begin
  Result := Ok(n?);
end;

function Plain: longint;
begin
  Result := Get()?;
end;

procedure Proc;
var x: longint;
begin
  x := Get()?;
end;

var
  n: longint;
begin
  n := Get()?;
end.
