{ A unit with its own types of these names. }
unit sizes;

interface

type
  Int32 = (None, One, Many);
  UInt8 = record
    Low, High: Int16;
  end;
  PInt8 = ^UInt8;

function Count(N: LongInt): Int32;

implementation

function Count(N: LongInt): Int32;
begin
  case N of
    0: Count := None;
    1: Count := One;
  else
    Count := Many;
  end;
end;

end.
