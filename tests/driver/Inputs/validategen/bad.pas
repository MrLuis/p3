program bad;
{$H+}
{$modeswitch advancedrecords}
uses sysutils;
type
  [Validate]
  TBad = partial record
    [Range(1, 2)] Name: string;
    [Required] Count: Integer;
    [MinLength(3)] Flag: Boolean;
    [Range(1)] Size: Integer;
  end;
begin
end.
