{ String-keyed case, and case as an expression (objfpc): a case on a string
  compares it with each label in turn; `case x of a: v; else w end` is a value,
  the one of the arm chosen (only that arm is evaluated), and needs an else
  unless its labels cover every value of an enumeration or boolean selector.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/caseexpr.expected
}
program caseexpr;

uses sysutils;

type
  TColor = (Red, Green, Blue);

var
  Calls: integer;

function Next(const S: string): string;
begin
  Inc(Calls);
  Result := S;
end;

function Code(const Method: string): integer;
begin
  case Method of
    'GET', 'HEAD': Result := 200;
    'POST': Result := 201;
  else
    Result := 405;
  end;
end;

function ColorName(C: TColor): string;
begin
  Result := case C of
    Red: 'red';
    Green: 'green';
    Blue: 'blue';
  end;
end;

function Size(N: integer): string;
begin
  Result := case N of
    0: 'none';
    1..9: 'few';
    10, 11, 12: 'dozen';
  else
    'many';
  end;
end;

function Flag(B: boolean): integer;
begin
  Result := case B of True: 1; False: 0 end;
end;

var
  M, S: string;
  Wide: double;
begin
  { string case statement }
  writeln(Code('GET'), ' ', Code('HEAD'), ' ', Code('POST'), ' ', Code('PUT'));
  { the selector is evaluated once }
  Calls := 0;
  case Next('b') of
    'a': writeln('is a');
    'b': writeln('is b');
    'c': writeln('is c');
  end;
  writeln('calls=', Calls);
  { no else, no match: nothing happens }
  case M of
    'x': writeln('x');
  end;
  M := 'Post';
  var Status := case LowerCase(M) of
    'get': 200;
    'post': 201;
  else
    405;
  end;
  writeln(Status);
  { enumeration and boolean selectors need no else }
  writeln(ColorName(Red), ' ', ColorName(Green), ' ', ColorName(Blue));
  writeln(Flag(true), Flag(false));
  writeln(Size(0), ' ', Size(5), ' ', Size(11), ' ', Size(99));
  { common type of the arms, and the type wanted }
  Wide := case M of 'Post': 1; else 2.5 end;
  writeln(Wide:0:1);
  S := 'v=' + case Status of 201: 'created'; else 'other' end;
  writeln(S);
  { only the arm chosen is evaluated }
  Calls := 0;
  S := case 2 of 1: Next('one'); 2: Next('two'); else Next('many') end;
  writeln(S, ' ', Calls);
  { nested }
  writeln(case M of
            'Post': case Status of 201: 'p201'; else 'p' end;
          else
            'other'
          end);
end.
