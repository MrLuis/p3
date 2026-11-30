{ No semicolon after the body of a class constructor outside a class
  (frontend.test: both compilers name it the same way). }
program nosemi;
class constructor X;
begin
end
begin
end.
