{ Enumerations with numbers in a unit's interface: at unit level, in a set's
  type, in a class and in a generic class. }
unit kinds;
interface
const
  Start = 40;
type
  TKind = (kNone = -1, kA = Start, kB, kC = $64);
  TKinds = set of (sA = 3, sB = 9);
  THolder = class
  public type
    TIn = (inA = 7, inB = Ord(inA) * 2);
  end;
  generic TBox<T> = class
  public type
    TState = (stOff = 2, stOn = 6);
  public
    State: TState;
    Item: T;
  end;
function KindName(K: TKind): string;
implementation
function KindName(K: TKind): string;
begin
  case K of
    kNone: Result := 'none';
    kA..kB: Result := 'ab';
  else
    Result := 'c';
  end;
end;
end.
