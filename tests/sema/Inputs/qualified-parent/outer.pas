unit Outer;
{$interfaces corba}

interface

type
  IFoo = interface
    procedure Foo;
  end;

  TOuter = class
  private
    type
      TPriv = class
      end;
  strict private
    type
      TStrict = class
      end;
  protected
    type
      TProt = class
      end;
  public
    const
      K = 3;
    type
      TNum = longint;
      TInner = class
        N: longint;
      end;
  end;

implementation

end.
