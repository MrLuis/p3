{ The range and overflow checks of the types: the argument names one that
  fails, and without one nothing does. }
program checks;
{$R+}{$Q+}

function Wide(N: Int64): Int64;
begin
  Wide := N;
end;

var
  I8: Int8;
  I16: Int16;
  I32: Int32;
  U8: UInt8;
  U16: UInt16;
  U32: UInt32;
begin
  I8 := Wide(-128);
  U8 := Wide(255);
  I16 := Wide(-32768);
  U16 := Wide(65535);
  I32 := Wide(-2147483648);
  U32 := Wide(4294967295);
  writeln(I8, ' ', U8, ' ', I16, ' ', U16, ' ', I32, ' ', U32);
  case ParamStr(1) of
    'int8': I8 := Wide(128);
    'uint8': U8 := Wide(-1);
    'int16': I16 := Wide(-32769);
    'uint16': U16 := Wide(65536);
    'int32': I32 := Wide(2147483648);
    'uint32': U32 := Wide(4294967296);
    'sum': I32 := I32 - 1;
    'inc': Inc(U8);
  end;
  writeln('passed');
end.
