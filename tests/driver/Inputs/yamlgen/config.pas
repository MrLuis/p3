unit config;
{$H+}
{$modeswitch advancedrecords}
interface

uses yaml;

type
  TYears = Integer;

  [Yaml]
  TRole = (Admin, Editor, Viewer);

  [Yaml]
  TServer = partial record
    Host: string;
    [YamlName('listen-port')] Port: Word;
  end;

  [Yaml]
  TConfig = partial class
  public
    Title: string;
    Version: string;
    Debug: Boolean;
    Ratio: Double;
    Big: QWord;
    Age: TYears;
    Role: TRole;
    Roles: array of TRole;
    Main: TServer;
    Mirrors: array of TServer;
    Matrix: array of array of Integer;
    Parent: TConfig;
    [Skip] Cache: Pointer;
  end;

implementation

end.
