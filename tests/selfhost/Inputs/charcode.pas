{ A character code before the implementation, with no quote to follow it:
  the search for the word must not take the rest of the file for a string
  (unit-files.test). }
unit charcode;

interface

const
  NewLine = #10;

function Twice(n: integer): integer;

implementation

function Twice(n: integer): integer;
begin
  Twice := n * 2;
end;

end.
