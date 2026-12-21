unit ugeo;

interface

type
  TBase = class
    procedure Run(a: longint; const s: string); virtual;
  end;
  TKid = class(TBase)
    procedure Run(a: longint; const s: string); override;
  end;

procedure Plot(x, y: longint; z: double = 1.5);

implementation

procedure Plot(x, y: longint; z: double);
begin
  if x > 0 then
    Plot(x - 1, y);
end;

procedure TBase.Run(a: longint; const s: string);
begin
  Plot(a, 2, 3.0);
end;

procedure TKid.Run(a: longint; const s: string);
begin
  inherited Run(a, s);
end;

end.
