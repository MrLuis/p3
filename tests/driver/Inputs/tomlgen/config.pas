unit config;
{$H+}
{$modeswitch advancedrecords}
interface

uses toml;

type
  TYears = Integer;

  [Toml]
  TRole = (Admin, Editor, Viewer);

  [Toml]
  TServer = partial record
    Host: string;
    [TomlName('listen-port')] Port: Word;
  end;

  [Toml]
  TConfig = partial class
  public
    Title: string;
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
