program syntax;
type
  TR = record a: longint; static assert(true) b: byte; end;
  TC = class static assert; x: longint; end;
  TD = class static assert(1 = 1 end;
begin
  static assert;
  static assert(true) static assert(false, 'no semicolon');
end.
