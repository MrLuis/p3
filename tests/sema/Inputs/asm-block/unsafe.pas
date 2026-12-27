program p;
begin
  asm nop end;
  unsafe asm nop end; end;
  {$ifdef CPUX86_64} asm nop end {$endif}
end.
