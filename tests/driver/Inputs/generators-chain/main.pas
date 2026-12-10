{$H+}
program main;
{ TPerson has fields of the types the generators have to tell apart: an
  alias, an enumeration and a record from another unit, a named dynamic
  array, an array of a record and a set. }
{$modeswitch advancedrecords}
uses types;

type
  [Describe]
  [Report]
  TPerson = partial record
    Name: string;
    Age: TAlias;
    Role: TRole;
    Home: TAddress;
    Tags: TTags;
    Previous: array of TAddress;
    Marks: set of TRole;
    Score: Double;
  end;

var
  P: TPerson;
begin
  WriteLn(P.Describe);
  WriteLn(P.Report);
end.
