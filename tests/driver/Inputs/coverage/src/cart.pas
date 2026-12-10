unit cart;
interface
uses sysutils;
function Total(unitPrice, quantity: integer): integer;
function Discount(total: integer): integer;
implementation
function Total(unitPrice, quantity: integer): integer;
begin
  if quantity < 0 then
    raise Exception.Create('negative quantity');
  Result := unitPrice * quantity;
end;
function Discount(total: integer): integer;
begin
  Result := total div 10;
end;
end.
