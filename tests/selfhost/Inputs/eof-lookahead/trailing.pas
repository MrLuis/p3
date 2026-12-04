program trailing;
{ Bad bytes after the final end. A generic specialized from a unit makes the
  C++ compiler lex one token beyond the end of the program, so it reports
  the invalid character; the self-hosted compiler has to as well. }
uses threading;
type TC = specialize TAtomic<Integer>;
begin
end.Ræe‰