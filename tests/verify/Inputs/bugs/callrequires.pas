// The bug: the call does not meet the callee's requires
program callrequiresbug;
procedure Withdraw(var Balance: Integer; Amount: Integer);
  requires (Amount > 0) and (Amount <= Balance);
  ensures Balance = old(Balance) - Amount;
begin
  Balance := Balance - Amount;
end;
procedure CallRequires(var Balance: Integer);
  requires Balance >= 0;
begin
  Withdraw(Balance, 10);
end;
begin
end.
