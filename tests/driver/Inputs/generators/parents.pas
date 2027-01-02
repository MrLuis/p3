program parents;

uses SysUtils;

type
  TBase = class
  end;
  TOuter = class
    type
      TInner = class
      end;
  end;
  [Describe]
  TPlain = class(TBase)
  end;
  [Describe]
  TNested = class(TOuter.TInner)
  end;
  [Describe]
  TUnit = class(SysUtils.Exception)
  end;

begin
end.
