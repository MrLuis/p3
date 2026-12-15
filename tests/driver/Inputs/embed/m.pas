unit m;
interface
uses d;
function Size: longint;
implementation
function Size: longint; begin Size := SizeOf(Data) end;
end.
