program useserror;
uses sysutils, classes;

{ A word such as 'iterator' makes the parser ask whether the name is
  declared, which loads the used units while parsing. The error comes
  after that. }
var
  Lines: iterator string;
begin
  X := ;
end.
