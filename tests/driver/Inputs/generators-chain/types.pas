unit types;
{ The types of the semantic-model test: an enumeration and a record that
  are not generator targets themselves except TAddress, and a record that
  two generators work on. }

interface

type
  TRole = (rAdmin, rUser);

  [Plain]
  TAddress = record
    Street: string;
  end;

  TTags = array of string;

  TAlias = Integer;

implementation

end.
