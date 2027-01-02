{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ Command-line argument, flag, and subcommand parser.

  Supports:
    - Long flags: --flag=value, --flag value, --bool, --no-bool
    - Short flags: -f, -f value, -fvalue
    - '--' separator to treat remaining arguments as positionals
    - Subcommands registered with AddCommand
    - Environment variable fallback for flags not passed on the command line
    - Generated --help / -h usage text

  Needs --mode=objfpc. }
unit cli;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses cli_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

type
  ECliError = class(Exception);
  TCliStringArray = array of string;
  TCliFlagKind = (cfBool, cfString, cfInt);

  TCliFlagDef = record
    Kind: TCliFlagKind;
    LongName: string;
    ShortName: string;
    Help: string;
    EnvVar: string;
    DefaultStr: string;
    DefaultInt: Integer;
    IsSet: Boolean;
    BoolVal: Boolean;
    StrVal: string;
    IntVal: Integer;
  end;

  TCliCmdDef = record
    Name: string;
    Help: string;
  end;

  TCliApp = class
  private
    FName: string;
    FDescription: string;
    FFlags: array of TCliFlagDef;
    FCommands: array of TCliCmdDef;
    FCommand: string;
    FPositionals: TCliStringArray;
    FHelpRequested: Boolean;
    function FindLong(const Name: string): Integer;
    function FindShort(const Name: string): Integer;
    function IsCommand(const Name: string): Boolean;
    procedure ApplyValue(Idx: Integer; const Val: string);
    procedure ApplyEnvDefaults;
    procedure AddPositional(const S: string);
  public
    constructor Create(const Name, Description: string);
    procedure AddBoolFlag(const LongName, ShortName, Help: string;
                          const EnvVar: string = '');
    procedure AddStringFlag(const LongName, ShortName, DefaultVal, Help: string;
                            const EnvVar: string = '');
    procedure AddIntFlag(const LongName, ShortName: string; DefaultVal: Integer;
                         const Help: string; const EnvVar: string = '');
    procedure AddCommand(const Name, Help: string);
    procedure ParseArgs(const Args: array of string);
    procedure Parse;
    function HasFlag(const LongName: string): Boolean;
    function GetBool(const LongName: string): Boolean;
    function GetString(const LongName: string): string;
    function GetInt(const LongName: string): Integer;
    function HelpText: string;
    property Name: string read FName;
    property Command: string read FCommand;
    property Positionals: TCliStringArray read FPositionals;
    property HelpRequested: Boolean read FHelpRequested;
  end;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

constructor TCliApp.Create(const Name, Description: string);
begin
  inherited Create;
  FName := Name;
  FDescription := Description;
  FCommand := '';
  FHelpRequested := False;
end;

function TCliApp.FindLong(const Name: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FFlags) do
    if FFlags[I].LongName = Name then
      exit(I);
  Result := -1;
end;

function TCliApp.FindShort(const Name: string): Integer;
var
  I: Integer;
begin
  if Name = '' then
    exit(-1);
  for I := 0 to High(FFlags) do
    if FFlags[I].ShortName = Name then
      exit(I);
  Result := -1;
end;

function TCliApp.IsCommand(const Name: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FCommands) do
    if FCommands[I].Name = Name then
      exit(True);
  Result := False;
end;

procedure TCliApp.AddBoolFlag(const LongName, ShortName, Help: string;
                              const EnvVar: string);
var
  N: Integer;
begin
  N := Length(FFlags);
  SetLength(FFlags, N + 1);
  FFlags[N].Kind := cfBool;
  FFlags[N].LongName := LongName;
  FFlags[N].ShortName := ShortName;
  FFlags[N].Help := Help;
  FFlags[N].EnvVar := EnvVar;
  FFlags[N].IsSet := False;
  FFlags[N].BoolVal := False;
end;

procedure TCliApp.AddStringFlag(const LongName, ShortName, DefaultVal, Help: string;
                                const EnvVar: string);
var
  N: Integer;
begin
  N := Length(FFlags);
  SetLength(FFlags, N + 1);
  FFlags[N].Kind := cfString;
  FFlags[N].LongName := LongName;
  FFlags[N].ShortName := ShortName;
  FFlags[N].Help := Help;
  FFlags[N].EnvVar := EnvVar;
  FFlags[N].DefaultStr := DefaultVal;
  FFlags[N].StrVal := DefaultVal;
  FFlags[N].IsSet := False;
end;

procedure TCliApp.AddIntFlag(const LongName, ShortName: string; DefaultVal: Integer;
                             const Help: string; const EnvVar: string);
var
  N: Integer;
begin
  N := Length(FFlags);
  SetLength(FFlags, N + 1);
  FFlags[N].Kind := cfInt;
  FFlags[N].LongName := LongName;
  FFlags[N].ShortName := ShortName;
  FFlags[N].Help := Help;
  FFlags[N].EnvVar := EnvVar;
  FFlags[N].DefaultInt := DefaultVal;
  FFlags[N].IntVal := DefaultVal;
  FFlags[N].IsSet := False;
end;

procedure TCliApp.AddCommand(const Name, Help: string);
var
  N: Integer;
begin
  N := Length(FCommands);
  SetLength(FCommands, N + 1);
  FCommands[N].Name := Name;
  FCommands[N].Help := Help;
end;

procedure TCliApp.ApplyValue(Idx: Integer; const Val: string);
var
  Parsed: Integer;
  Lo: string;
begin
  case FFlags[Idx].Kind of
    cfBool:
      begin
        Lo := LowerCase(Val);
        if (Lo = '1') or (Lo = 'true') or (Lo = 'yes') or (Lo = 'on') then
          FFlags[Idx].BoolVal := True
        else if (Lo = '0') or (Lo = 'false') or (Lo = 'no') or (Lo = 'off') then
          FFlags[Idx].BoolVal := False
        else
          raise ECliError.Create('invalid boolean value for --' +
                                 FFlags[Idx].LongName + ': ' + Val);
      end;
    cfString:
      FFlags[Idx].StrVal := Val;
    cfInt:
      begin
        if not TryStrToInt(Val, Parsed) then
          raise ECliError.Create('invalid integer value for --' +
                                 FFlags[Idx].LongName + ': ' + Val);
        FFlags[Idx].IntVal := Parsed;
      end;
  end;
  FFlags[Idx].IsSet := True;
end;

procedure TCliApp.ApplyEnvDefaults;
var
  I: Integer;
  EnvVal: string;
begin
  for I := 0 to High(FFlags) do
  begin
    if (not FFlags[I].IsSet) and (FFlags[I].EnvVar <> '') then
    begin
      EnvVal := GetEnvironmentVariable(FFlags[I].EnvVar);
      if EnvVal <> '' then
        ApplyValue(I, EnvVal);
    end;
  end;
end;

procedure TCliApp.AddPositional(const S: string);
var
  N: Integer;
begin
  N := Length(FPositionals);
  SetLength(FPositionals, N + 1);
  FPositionals[N] := S;
end;

procedure TCliApp.ParseArgs(const Args: array of string);
var
  I, EqPos, Idx: Integer;
  A, Key, Val: string;
  EndFlags: Boolean;
begin
  FCommand := '';
  SetLength(FPositionals, 0);
  FHelpRequested := False;
  for I := 0 to High(FFlags) do
  begin
    FFlags[I].IsSet := False;
    FFlags[I].BoolVal := False;
    FFlags[I].StrVal := FFlags[I].DefaultStr;
    FFlags[I].IntVal := FFlags[I].DefaultInt;
  end;

  EndFlags := False;
  I := 0;
  while I <= High(Args) do
  begin
    A := Args[I];
    if EndFlags then
    begin
      AddPositional(A);
      Inc(I);
      continue;
    end;

    if A = '--' then
    begin
      EndFlags := True;
      Inc(I);
      continue;
    end;

    if (A = '--help') or (A = '-h') then
    begin
      FHelpRequested := True;
      Inc(I);
      continue;
    end;

    if Copy(A, 1, 2) = '--' then
    begin
      Key := Copy(A, 3, Length(A));
      EqPos := Pos('=', Key);
      if EqPos > 0 then
      begin
        Val := Copy(Key, EqPos + 1, Length(Key));
        Key := Copy(Key, 1, EqPos - 1);
        Idx := FindLong(Key);
        if Idx < 0 then
          raise ECliError.Create('unknown flag: --' + Key);
        ApplyValue(Idx, Val);
      end
      else
      begin
        Idx := FindLong(Key);
        if (Idx < 0) and (Copy(Key, 1, 3) = 'no-') then
        begin
          Idx := FindLong(Copy(Key, 4, Length(Key)));
          if (Idx >= 0) and (FFlags[Idx].Kind = cfBool) then
          begin
            FFlags[Idx].BoolVal := False;
            FFlags[Idx].IsSet := True;
            Inc(I);
            continue;
          end;
          Idx := -1;
        end;
        if Idx < 0 then
          raise ECliError.Create('unknown flag: --' + Key);
        if FFlags[Idx].Kind = cfBool then
        begin
          FFlags[Idx].BoolVal := True;
          FFlags[Idx].IsSet := True;
        end
        else
        begin
          if I + 1 > High(Args) then
            raise ECliError.Create('missing value for flag: --' + Key);
          Inc(I);
          ApplyValue(Idx, Args[I]);
        end;
      end;
      Inc(I);
      continue;
    end;

    if (Length(A) >= 2) and (A[1] = '-') then
    begin
      Key := A[2];
      Idx := FindShort(Key);
      if Idx < 0 then
        raise ECliError.Create('unknown flag: -' + Key);
      if FFlags[Idx].Kind = cfBool then
      begin
        FFlags[Idx].BoolVal := True;
        FFlags[Idx].IsSet := True;
      end
      else if Length(A) > 2 then
        ApplyValue(Idx, Copy(A, 3, Length(A)))
      else
      begin
        if I + 1 > High(Args) then
          raise ECliError.Create('missing value for flag: -' + Key);
        Inc(I);
        ApplyValue(Idx, Args[I]);
      end;
      Inc(I);
      continue;
    end;

    if (FCommand = '') and (Length(FPositionals) = 0) and IsCommand(A) then
      FCommand := A
    else
      AddPositional(A);
    Inc(I);
  end;

  ApplyEnvDefaults;
end;

procedure TCliApp.Parse;
var
  Arr: TCliStringArray;
  I, N: Integer;
begin
  N := ParamCount;
  SetLength(Arr, N);
  for I := 1 to N do
    Arr[I - 1] := ParamStr(I);
  ParseArgs(Arr);
end;

function TCliApp.HasFlag(const LongName: string): Boolean;
var
  Idx: Integer;
begin
  Idx := FindLong(LongName);
  if Idx < 0 then
    raise ECliError.Create('undeclared flag: ' + LongName);
  Result := FFlags[Idx].IsSet;
end;

function TCliApp.GetBool(const LongName: string): Boolean;
var
  Idx: Integer;
begin
  Idx := FindLong(LongName);
  if Idx < 0 then
    raise ECliError.Create('undeclared flag: ' + LongName);
  Result := FFlags[Idx].BoolVal;
end;

function TCliApp.GetString(const LongName: string): string;
var
  Idx: Integer;
begin
  Idx := FindLong(LongName);
  if Idx < 0 then
    raise ECliError.Create('undeclared flag: ' + LongName);
  Result := FFlags[Idx].StrVal;
end;

function TCliApp.GetInt(const LongName: string): Integer;
var
  Idx: Integer;
begin
  Idx := FindLong(LongName);
  if Idx < 0 then
    raise ECliError.Create('undeclared flag: ' + LongName);
  Result := FFlags[Idx].IntVal;
end;

function TCliApp.HelpText: string;
var
  I: Integer;
  FlagSpec: string;
begin
  Result := FName;
  if FDescription <> '' then
    Result := Result + ' - ' + FDescription;
  Result := Result + LineEnding;
  Result := Result + 'Usage: ' + FName;
  if Length(FCommands) > 0 then
    Result := Result + ' <command>';
  Result := Result + ' [flags] [args...]' + LineEnding;

  if Length(FCommands) > 0 then
  begin
    Result := Result + LineEnding + 'Commands:' + LineEnding;
    for I := 0 to High(FCommands) do
      Result := Result + '  ' + FCommands[I].Name + '  ' + FCommands[I].Help + LineEnding;
  end;

  Result := Result + LineEnding + 'Flags:' + LineEnding;
  for I := 0 to High(FFlags) do
  begin
    FlagSpec := '  --' + FFlags[I].LongName;
    if FFlags[I].ShortName <> '' then
      FlagSpec := FlagSpec + ', -' + FFlags[I].ShortName;
    Result := Result + FlagSpec + '  ' + FFlags[I].Help;
    if FFlags[I].EnvVar <> '' then
      Result := Result + ' (env: ' + FFlags[I].EnvVar + ')';
    Result := Result + LineEnding;
  end;
  Result := Result + '  --help, -h  Show this help' + LineEnding;
end;

{$ENDIF}

end.
