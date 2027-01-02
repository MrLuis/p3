program qualifiedparent;

uses SysUtils;

type
  TOuter = class
    type
      TBase = class
      end;
      TNext = class(TOuter.TBase)
      end;
  end;
  TStrings2 = class(SysUtils.TStringList, TOuter.IOne, SysUtils.ITwo)
  end;
  TDeep = class(SysUtils.TOuter.TInner.TDeep);
  IMore = interface(TOuter.IOne)
  end;
  generic TBox<T> = class(specialize TBase<T>, TOuter.IOne)
  end;
  TRef = class of SysUtils.TList;
  PList = ^SysUtils.TList;
  TRange = SysUtils.soBeginning..SysUtils.soEnd;

begin
end.
