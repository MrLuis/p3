unit shoutbench;
{$H+}
interface
uses benchmarking, sysutils, word;
procedure ShoutShort;
procedure Raises;
procedure Halts;
implementation

var
  input: string;

[Bench]
procedure ShoutShort;
begin
  Keep(Shout(input));
end;

[Bench]
procedure Raises;
begin
  raise Exception.Create('broken');
end;

[Bench]
procedure Halts;
begin
  halt(3);
end;

initialization
  input := Opaque('hi');
end.
