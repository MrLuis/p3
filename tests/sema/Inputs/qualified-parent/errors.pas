program errors;
{$interfaces corba}

uses Outer;

type
  TFwd = class;
  TPlain = class(TObject)
  strict private
    type
      TOwn = class
      end;
      { its own class may use it }
      TOwnChild = class(TPlain.TOwn)
      end;
    type
      IAlias = IFoo;
  public
    type
      IFree = IFoo;
  end;
  E1 = class(TOuter.TNum) end;
  E2 = class(TOuter.K) end;
  E3 = class(TOuter.TNone) end;
  E4 = class(TNone.TInner) end;
  E5 = class(Outer.TNone) end;
  E6 = class(Outer.TOuter.TNone) end;
  E7 = class(TOuter.K.TInner) end;
  E8 = class(TOuter.TPriv) end;
  E9 = class(TOuter.TStrict) end;
  E10 = class(TOuter.TProt) end;
  E11 = class(TPlain.TOwn) end;
  E12 = class(TOuter)
    type
      E12In = class(TOuter.TProt) end;
  end;
  E13 = class(TFwd.TIn) end;
  E14 = class(E14.TIn)
    type
      TIn = class end;
  end;
  E15 = class
    type
      TIn = class(E15.TLater) end;
      TSame = class(E15.TSame) end;
      TLater = class end;
  end;
  E16 = class(TOuter.TInner, TOuter.TInner) end;
  E17 = class(TOuter.TInner, TPlain.IFree) end;
  E18 = interface(TOuter.TInner) end;
  E19 = class(TOuter.TInner)
    N: longint;
  end;
  E20 = class of Outer.IFoo;
  E21 = class(TOuter.TInner, TPlain.IFree, Outer.IFoo)
    procedure Foo;
  end;
  TFwd = class
    type
      TIn = class end;
  end;
  E22 = ^Outer.TNone;

procedure E21.Foo;
begin
end;

begin
end.
