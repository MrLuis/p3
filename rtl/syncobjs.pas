{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ Cross-platform synchronization primitives: TCriticalSection, TEvent,
  TSimpleEvent, TReadWriteLock, and TCountdownEvent.

  Uses the p3 runtime's cross-platform mutex primitives (__pas_mutex_*),
  so it works identically on Linux, macOS, and Windows.
  Needs --mode=objfpc. }
unit syncobjs;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses syncobjs_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

const
  INFINITE = Cardinal($FFFFFFFF);

type
  TWaitResult = (wrSignaled, wrTimeout, wrAbandoned, wrError);

  TSynchroObject = class
  public
    procedure Acquire; virtual;
    procedure Release; virtual;
  end;

  TCriticalSection = class(TSynchroObject)
  private
    FMutex: Pointer;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Acquire; override;
    procedure Release; override;
    procedure Enter;
    procedure Leave;
  end;

  TEvent = class(TSynchroObject)
  private
    FMutex: Pointer;
    FManualReset: Boolean;
    FSignaled: Boolean;
  public
    constructor Create(ManualReset: Boolean = True; InitialState: Boolean = False);
    destructor Destroy; override;
    procedure SetEvent;
    procedure ResetEvent;
    function WaitFor(TimeoutMs: Cardinal = INFINITE): TWaitResult;
    procedure Acquire; override;
    procedure Release; override;
  end;

  TSimpleEvent = class(TEvent)
  public
    constructor Create;
  end;

  TReadWriteLock = class
  private
    FMutex: Pointer;
    FReaders: Integer;
    FWriter: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure BeginRead;
    procedure EndRead;
    procedure BeginWrite;
    procedure EndWrite;
  end;

  TCountdownEvent = class
  private
    FMutex: Pointer;
    FCount: Integer;
  public
    constructor Create(InitialCount: Integer);
    destructor Destroy; override;
    procedure Signal(Count: Integer = 1);
    procedure AddCount(Count: Integer = 1);
    function Wait(TimeoutMs: Cardinal = INFINITE): TWaitResult;
    function CurrentCount: Integer;
  end;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

function so_mutex_new: Pointer; cdecl; external name '__pas_mutex_new';
procedure so_mutex_free(m: Pointer); cdecl; external name '__pas_mutex_free';
procedure so_mutex_lock(m: Pointer); cdecl; external name '__pas_mutex_lock';
procedure so_mutex_unlock(m: Pointer); cdecl; external name '__pas_mutex_unlock';

function NowMs: Int64;
begin
  Result := Trunc(Now * 86400000.0);
end;

{ ---- TSynchroObject ---- }

procedure TSynchroObject.Acquire;
begin
end;

procedure TSynchroObject.Release;
begin
end;

{ ---- TCriticalSection ---- }

constructor TCriticalSection.Create;
begin
  inherited Create;
  unsafe
    FMutex := so_mutex_new;
  end;
end;

destructor TCriticalSection.Destroy;
begin
  if FMutex <> nil then
  begin
    unsafe
      so_mutex_free(FMutex);
    end;
    FMutex := nil;
  end;
  inherited Destroy;
end;

procedure TCriticalSection.Acquire;
begin
  unsafe
    so_mutex_lock(FMutex);
  end;
end;

procedure TCriticalSection.Release;
begin
  unsafe
    so_mutex_unlock(FMutex);
  end;
end;

procedure TCriticalSection.Enter;
begin
  Acquire;
end;

procedure TCriticalSection.Leave;
begin
  Release;
end;

{ ---- TEvent ---- }

constructor TEvent.Create(ManualReset: Boolean; InitialState: Boolean);
begin
  inherited Create;
  unsafe
    FMutex := so_mutex_new;
  end;
  FManualReset := ManualReset;
  FSignaled := InitialState;
end;

destructor TEvent.Destroy;
begin
  if FMutex <> nil then
  begin
    unsafe
      so_mutex_free(FMutex);
    end;
    FMutex := nil;
  end;
  inherited Destroy;
end;

procedure TEvent.SetEvent;
begin
  unsafe
    so_mutex_lock(FMutex);
  end;
  FSignaled := True;
  unsafe
    so_mutex_unlock(FMutex);
  end;
end;

procedure TEvent.ResetEvent;
begin
  unsafe
    so_mutex_lock(FMutex);
  end;
  FSignaled := False;
  unsafe
    so_mutex_unlock(FMutex);
  end;
end;

function TEvent.WaitFor(TimeoutMs: Cardinal): TWaitResult;
var
  Deadline: Int64;
begin
  if TimeoutMs = INFINITE then
    Deadline := 0
  else
    Deadline := NowMs + Int64(TimeoutMs);

  while True do
  begin
    unsafe
      so_mutex_lock(FMutex);
    end;
    if FSignaled then
    begin
      if not FManualReset then
        FSignaled := False;
      unsafe
        so_mutex_unlock(FMutex);
      end;
      exit(wrSignaled);
    end;
    unsafe
      so_mutex_unlock(FMutex);
    end;

    if (TimeoutMs <> INFINITE) and (NowMs >= Deadline) then
      exit(wrTimeout);
    Sleep(1);
  end;
end;

procedure TEvent.Acquire;
begin
  WaitFor(INFINITE);
end;

procedure TEvent.Release;
begin
  SetEvent;
end;

{ ---- TSimpleEvent ---- }

constructor TSimpleEvent.Create;
begin
  inherited Create(True, False);
end;

{ ---- TReadWriteLock ---- }

constructor TReadWriteLock.Create;
begin
  inherited Create;
  unsafe
    FMutex := so_mutex_new;
  end;
  FReaders := 0;
  FWriter := False;
end;

destructor TReadWriteLock.Destroy;
begin
  if FMutex <> nil then
  begin
    unsafe
      so_mutex_free(FMutex);
    end;
    FMutex := nil;
  end;
  inherited Destroy;
end;

procedure TReadWriteLock.BeginRead;
begin
  while True do
  begin
    unsafe
      so_mutex_lock(FMutex);
    end;
    if not FWriter then
    begin
      Inc(FReaders);
      unsafe
        so_mutex_unlock(FMutex);
      end;
      exit;
    end;
    unsafe
      so_mutex_unlock(FMutex);
    end;
    Sleep(1);
  end;
end;

procedure TReadWriteLock.EndRead;
begin
  unsafe
    so_mutex_lock(FMutex);
  end;
  if FReaders > 0 then
    Dec(FReaders);
  unsafe
    so_mutex_unlock(FMutex);
  end;
end;

procedure TReadWriteLock.BeginWrite;
begin
  while True do
  begin
    unsafe
      so_mutex_lock(FMutex);
    end;
    if (not FWriter) and (FReaders = 0) then
    begin
      FWriter := True;
      unsafe
        so_mutex_unlock(FMutex);
      end;
      exit;
    end;
    unsafe
      so_mutex_unlock(FMutex);
    end;
    Sleep(1);
  end;
end;

procedure TReadWriteLock.EndWrite;
begin
  unsafe
    so_mutex_lock(FMutex);
  end;
  FWriter := False;
  unsafe
    so_mutex_unlock(FMutex);
  end;
end;

{ ---- TCountdownEvent ---- }

constructor TCountdownEvent.Create(InitialCount: Integer);
begin
  inherited Create;
  unsafe
    FMutex := so_mutex_new;
  end;
  if InitialCount < 0 then
    FCount := 0
  else
    FCount := InitialCount;
end;

destructor TCountdownEvent.Destroy;
begin
  if FMutex <> nil then
  begin
    unsafe
      so_mutex_free(FMutex);
    end;
    FMutex := nil;
  end;
  inherited Destroy;
end;

procedure TCountdownEvent.Signal(Count: Integer);
begin
  unsafe
    so_mutex_lock(FMutex);
  end;
  Dec(FCount, Count);
  if FCount < 0 then
    FCount := 0;
  unsafe
    so_mutex_unlock(FMutex);
  end;
end;

procedure TCountdownEvent.AddCount(Count: Integer);
begin
  if Count <= 0 then
    exit;
  unsafe
    so_mutex_lock(FMutex);
  end;
  Inc(FCount, Count);
  unsafe
    so_mutex_unlock(FMutex);
  end;
end;

function TCountdownEvent.Wait(TimeoutMs: Cardinal): TWaitResult;
var
  Deadline: Int64;
begin
  if TimeoutMs = INFINITE then
    Deadline := 0
  else
    Deadline := NowMs + Int64(TimeoutMs);

  while True do
  begin
    unsafe
      so_mutex_lock(FMutex);
    end;
    if FCount = 0 then
    begin
      unsafe
        so_mutex_unlock(FMutex);
      end;
      exit(wrSignaled);
    end;
    unsafe
      so_mutex_unlock(FMutex);
    end;

    if (TimeoutMs <> INFINITE) and (NowMs >= Deadline) then
      exit(wrTimeout);
    Sleep(1);
  end;
end;

function TCountdownEvent.CurrentCount: Integer;
begin
  unsafe
    so_mutex_lock(FMutex);
  end;
  Result := FCount;
  unsafe
    so_mutex_unlock(FMutex);
  end;
end;

{$ENDIF}

end.
