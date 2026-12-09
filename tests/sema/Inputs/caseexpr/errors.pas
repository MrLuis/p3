program errors;
uses sysutils;
type TColor = (Red, Green, Blue);
var
  S: string;
  C: TColor;
  N: integer;
begin
  S := case N of 1: 'a'; 2: 'b' end;
  S := case C of Red: 'r'; Green: 'g' end;
  S := case N of 1: 'a'; 1: 'b'; else 'c' end;
  S := case N of 1: 'a'; else 2 end;
  case S of
    'a', 'b': N := 1;
    'a': N := 2;
    'c'..'d': N := 3;
    1: N := 4;
  end;
  case 2.5 of
    1: N := 1;
  end;
end.
