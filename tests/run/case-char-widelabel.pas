{ A case label that is a wide character, for a char selector, is the char it
  converts to ('?' for one char cannot hold): both compilers give the same
  code and the arm of '?' is taken.
  RUN: %p3 --mode=objfpc %s -o %t 2>/dev/null
  RUN: %t | diff - %S/case-char-widelabel.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2 2>/dev/null
  RUN: %t.O2 | diff - %S/case-char-widelabel.expected
}
program casecharwidelabel;

procedure Show(c: char);
begin
  case c of
    'a'..'p': writeln('letter');
    #$D800..#$DFFF: writeln('surrogate');
  else
    writeln('other');
  end;
end;

begin
  Show('a');
  Show('?');
  Show('z');
end.
