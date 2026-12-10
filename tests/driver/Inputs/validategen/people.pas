unit people;
{$H+}
{$modeswitch advancedrecords}
interface

uses sysutils;

type
  TYears = Integer;
  TNames = array of string;

  [Validate]
  TAddress = partial record
    [Required] City: string;
    [MaxLength(5)] Zip: string;
  end;

  [Validate]
  TPerson = partial record
    [Required] [MinLength(2)] Name: string;
    [Range(0, 150)] Age: TYears;
    [Range(-1.5, 1.5)] Balance: Double;
    [MinLength(1)] Aliases: TNames;
    Home: TAddress;
    Others: array of TAddress;
    [Skip] [Required] Scratch: string;
  end;

  [Validate]
  TTeam = partial class
  public
    [Required] Lead: TTeam;
    [Required] Title: string;
  end;

implementation

end.
