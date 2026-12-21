unit uempty;

interface

type
  TCounter = class
    procedure Tick;
  end;

procedure Helper;

implementation

procedure Helper;
begin
end;

type
  TLate = class
    procedure Go;
  end;

initialization
  Helper;
end.
