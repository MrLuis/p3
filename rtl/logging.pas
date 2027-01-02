{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ Structured, thread-safe logging unit with text and JSON formatters,
  level filtering, context fields, and pluggable output sinks.

    var Log := TLogger.Create(llInfo, lfJson);
    Log.AddField('service', 'api');
    Log.Info('started', [LF('port', 8080)]);

  Needs --mode=objfpc. }
unit logging;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses logging_needs_mode_objfpc;
{$ELSE}

uses SysUtils, threading;

type
  TLogLevel = (llDebug, llInfo, llWarn, llError);
  TLogFormat = (lfText, lfJson);

  TLogField = record
    Key: string;
    Value: string;
  end;

  TLogFieldArray = array of TLogField;

  TLogSink = reference to procedure(Level: TLogLevel; const Line: string);
  TLogLock = specialize TLocked<Integer>;

  TLogger = class
  private
    FMinLevel: TLogLevel;
    FFormat: TLogFormat;
    FIncludeTimestamp: Boolean;
    FFields: TLogFieldArray;
    FSink: TLogSink;
    FLock: TLogLock;
    FOwnsLock: Boolean;
    function FormatText(Level: TLogLevel; const Msg: string;
                        const Extra: array of TLogField): string;
    function FormatJson(Level: TLogLevel; const Msg: string;
                        const Extra: array of TLogField): string;
    procedure Emit(Level: TLogLevel; const Msg: string;
                   const Extra: array of TLogField);
  public
    constructor Create(MinLevel: TLogLevel = llInfo; Format: TLogFormat = lfText);
    destructor Destroy; override;
    procedure SetSink(Sink: TLogSink);
    procedure AddField(const Key, Value: string);
    function WithField(const Key, Value: string): TLogger;
    procedure Log(Level: TLogLevel; const Msg: string); overload;
    procedure Log(Level: TLogLevel; const Msg: string;
                  const Fields: array of TLogField); overload;
    procedure Debug(const Msg: string); overload;
    procedure Debug(const Msg: string; const Fields: array of TLogField); overload;
    procedure Info(const Msg: string); overload;
    procedure Info(const Msg: string; const Fields: array of TLogField); overload;
    procedure Warn(const Msg: string); overload;
    procedure Warn(const Msg: string; const Fields: array of TLogField); overload;
    procedure Error(const Msg: string); overload;
    procedure Error(const Msg: string; const Fields: array of TLogField); overload;
    property MinLevel: TLogLevel read FMinLevel write FMinLevel;
    property Format: TLogFormat read FFormat write FFormat;
    property IncludeTimestamp: Boolean read FIncludeTimestamp write FIncludeTimestamp;
  end;

function LogLevelName(Level: TLogLevel): string;
function LF(const Key, Value: string): TLogField; overload;
function LF(const Key: string; Value: Integer): TLogField; overload;
function LF(const Key: string; Value: Int64): TLogField; overload;
function LF(const Key: string; Value: Boolean): TLogField; overload;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

function LogLevelName(Level: TLogLevel): string;
begin
  case Level of
    llDebug: Result := 'DEBUG';
    llInfo:  Result := 'INFO';
    llWarn:  Result := 'WARN';
    llError: Result := 'ERROR';
  end;
end;

function LF(const Key, Value: string): TLogField;
begin
  Result.Key := Key;
  Result.Value := Value;
end;

function LF(const Key: string; Value: Integer): TLogField;
begin
  Result.Key := Key;
  Result.Value := IntToStr(Value);
end;

function LF(const Key: string; Value: Int64): TLogField;
begin
  Result.Key := Key;
  Result.Value := IntToStr(Value);
end;

function LF(const Key: string; Value: Boolean): TLogField;
begin
  Result.Key := Key;
  if Value then
    Result.Value := 'true'
  else
    Result.Value := 'false';
end;

function JsonEscape(const S: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    case C of
      '"':  Result := Result + '\"';
      '\':  Result := Result + '\\';
      #8:   Result := Result + '\b';
      #9:   Result := Result + '\t';
      #10:  Result := Result + '\n';
      #12:  Result := Result + '\f';
      #13:  Result := Result + '\r';
    else
      if Ord(C) < 32 then
        Result := Result + '\u00' + IntToHex(Ord(C), 2)
      else
        Result := Result + C;
    end;
  end;
end;

constructor TLogger.Create(MinLevel: TLogLevel; Format: TLogFormat);
begin
  inherited Create;
  FMinLevel := MinLevel;
  FFormat := Format;
  FIncludeTimestamp := True;
  FLock := TLogLock.Create(0);
  FOwnsLock := True;
end;

destructor TLogger.Destroy;
begin
  if FOwnsLock and (FLock <> nil) then
    FLock.Free;
  inherited Destroy;
end;

procedure TLogger.SetSink(Sink: TLogSink);
begin
  FLock.Use(procedure(var Dummy: Integer) => begin
    FSink := Sink;
  end);
end;

procedure TLogger.AddField(const Key, Value: string);
var
  K, V: string;
begin
  K := Key;
  V := Value;
  FLock.Use(procedure(var Dummy: Integer) => begin
    var N := Length(FFields);
    SetLength(FFields, N + 1);
    FFields[N].Key := K;
    FFields[N].Value := V;
  end);
end;

function TLogger.WithField(const Key, Value: string): TLogger;
var
  Child: TLogger;
  K, V: string;
begin
  K := Key;
  V := Value;
  Child := TLogger.Create(FMinLevel, FFormat);
  Child.FIncludeTimestamp := FIncludeTimestamp;
  Child.FSink := FSink;
  Child.FLock.Free;
  Child.FLock := FLock;
  Child.FOwnsLock := False;
  FLock.Use(procedure(var Dummy: Integer) => begin
    var N := Length(FFields);
    SetLength(Child.FFields, N + 1);
    for var I := 0 to N - 1 do
      Child.FFields[I] := FFields[I];
    Child.FFields[N].Key := K;
    Child.FFields[N].Value := V;
  end);
  Result := Child;
end;

function TLogger.FormatText(Level: TLogLevel; const Msg: string;
                            const Extra: array of TLogField): string;
var
  I: Integer;
begin
  Result := '';
  if FIncludeTimestamp then
    Result := FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', Now) + ' ';
  Result := Result + '[' + LogLevelName(Level) + '] ' + Msg;
  for I := 0 to High(FFields) do
    Result := Result + ' ' + FFields[I].Key + '=' + FFields[I].Value;
  for I := 0 to High(Extra) do
    Result := Result + ' ' + Extra[I].Key + '=' + Extra[I].Value;
end;

function TLogger.FormatJson(Level: TLogLevel; const Msg: string;
                            const Extra: array of TLogField): string;
var
  I: Integer;
begin
  Result := '{';
  if FIncludeTimestamp then
    Result := Result + '"ts":"' + FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', Now) + '",';
  Result := Result + '"level":"' + LogLevelName(Level) + '","msg":"' +
            JsonEscape(Msg) + '"';
  for I := 0 to High(FFields) do
    Result := Result + ',"' + JsonEscape(FFields[I].Key) + '":"' +
              JsonEscape(FFields[I].Value) + '"';
  for I := 0 to High(Extra) do
    Result := Result + ',"' + JsonEscape(Extra[I].Key) + '":"' +
              JsonEscape(Extra[I].Value) + '"';
  Result := Result + '}';
end;

procedure TLogger.Emit(Level: TLogLevel; const Msg: string;
                       const Extra: array of TLogField);
var
  M: string;
  ECopy: TLogFieldArray;
  I: Integer;
begin
  if Ord(Level) < Ord(FMinLevel) then
    exit;
  M := Msg;
  SetLength(ECopy, Length(Extra));
  for I := 0 to High(Extra) do
    ECopy[I] := Extra[I];
  FLock.Use(procedure(var Dummy: Integer) => begin
    var Line: string;
    if FFormat = lfJson then
      Line := FormatJson(Level, M, ECopy)
    else
      Line := FormatText(Level, M, ECopy);
    if Assigned(FSink) then
      FSink(Level, Line)
    else
      WriteLn(Line);
  end);
end;

procedure TLogger.Log(Level: TLogLevel; const Msg: string);
begin
  Emit(Level, Msg, []);
end;

procedure TLogger.Log(Level: TLogLevel; const Msg: string;
                      const Fields: array of TLogField);
begin
  Emit(Level, Msg, Fields);
end;

procedure TLogger.Debug(const Msg: string);
begin
  Emit(llDebug, Msg, []);
end;

procedure TLogger.Debug(const Msg: string; const Fields: array of TLogField);
begin
  Emit(llDebug, Msg, Fields);
end;

procedure TLogger.Info(const Msg: string);
begin
  Emit(llInfo, Msg, []);
end;

procedure TLogger.Info(const Msg: string; const Fields: array of TLogField);
begin
  Emit(llInfo, Msg, Fields);
end;

procedure TLogger.Warn(const Msg: string);
begin
  Emit(llWarn, Msg, []);
end;

procedure TLogger.Warn(const Msg: string; const Fields: array of TLogField);
begin
  Emit(llWarn, Msg, Fields);
end;

procedure TLogger.Error(const Msg: string);
begin
  Emit(llError, Msg, []);
end;

procedure TLogger.Error(const Msg: string; const Fields: array of TLogField);
begin
  Emit(llError, Msg, Fields);
end;

{$ENDIF}

end.
