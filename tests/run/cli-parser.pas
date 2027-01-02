{ Unit cli: command-line flag and subcommand parser.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/cli-parser.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/cli-parser.expected
}
{$H+}
program cli_test;
uses SysUtils, cli;

var
  App: TCliApp;
  Caught: Boolean;
begin
  App := TCliApp.Create('srv', 'Example HTTP server');
  try
    App.AddCommand('serve', 'Start listening');
    App.AddCommand('version', 'Print version');
    App.AddBoolFlag('verbose', 'v', 'Verbose logs');
    App.AddStringFlag('host', 'H', '127.0.0.1', 'Bind host');
    App.AddIntFlag('port', 'p', 8080, 'Bind port');

    App.ParseArgs(['serve', '-v', '--host=0.0.0.0', '-p', '9000', '--', '--literal']);
    WriteLn('cmd=', App.Command,
            ' verbose=', App.GetBool('verbose'),
            ' host=', App.GetString('host'),
            ' port=', App.GetInt('port'),
            ' poslen=', Length(App.Positionals),
            ' pos0=', App.Positionals[0]);

    App.ParseArgs(['--no-verbose', '-p9090', 'file.txt']);
    WriteLn('cmd=', App.Command,
            ' verbose=', App.GetBool('verbose'),
            ' set=', App.HasFlag('verbose'),
            ' host=', App.GetString('host'),
            ' port=', App.GetInt('port'),
            ' pos0=', App.Positionals[0]);

    App.ParseArgs(['--help']);
    WriteLn('help=', App.HelpRequested, ' hasusage=', Pos('Usage: srv', App.HelpText) > 0);

    Caught := False;
    try
      App.ParseArgs(['--port=notanumber']);
    except
      on E: ECliError do
        Caught := True;
    end;
    WriteLn('badint=', Caught);

    Caught := False;
    try
      App.ParseArgs(['--unknown']);
    except
      on E: ECliError do
        Caught := True;
    end;
    WriteLn('unknown=', Caught);
  finally
    App.Free;
  end;
end.
