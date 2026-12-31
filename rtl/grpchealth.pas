{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* grpchealth - gRPC's health service (grpc.health.v1), by which load
   balancers and orchestrators ask whether a server can take calls. Needs
   --mode=objfpc.

     H := TGrpcHealth.Create;            { the server as a whole: it can }
     H.Register(Server);
     H.SetStatus(Greeter_Service, true);
     ...
     H.SetStatus('', false);             { before it stops, or when it cannot }

   The messages, and THealthClient to ask others, are in the unit
   grpc_health_v1_health_pb. *)
unit grpchealth;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses grpchealth_needs_mode_objfpc;
{$ELSE}

uses threading, netgrpc, grpc_health_v1_health_pb;

type
  { Any thread may use it. Free it after the server. }
  TGrpcHealth = class(THealthServer)
  private
    FLock, FChange: Pointer;
    FNames: array of string;
    FServing: array of Boolean;
    function Find(const Service: string): Integer;
    function StatusOf(const Service: string): Integer;
  public
    constructor Create;
    destructor Destroy; override;
    { Service: its full name (Greeter_Service of a unit of p3proto's), or ''
      for the server as a whole }
    procedure SetStatus(const Service: string; Serving: Boolean);
    { of all that were set: before the server stops }
    procedure SetAll(Serving: Boolean);
    function Check(ACall: TGrpcServerCall; ARequest: THealthCheckRequest;
                   AReply: THealthCheckResponse): async; override;
    function List(ACall: TGrpcServerCall; ARequest: THealthListRequest;
                  AReply: THealthListResponse): async; override;
    function Watch(AStream: THealth_WatchServerStream;
                   ARequest: THealthCheckRequest): async; override;
  end;
{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

const
  { (as others do) }
  MaxListed = 100;

constructor TGrpcHealth.Create;
begin
  inherited Create;
  FLock := pas_mutex_new;
  FChange := pas_waitq_new;
  SetStatus('', true);
end;

destructor TGrpcHealth.Destroy;
begin
  pas_waitq_free(FChange);
  pas_mutex_free(FLock);
  inherited Destroy;
end;

{ (the lock is held in the next two) }
function TGrpcHealth.Find(const Service: string): Integer;
begin
  Result := High(FNames);
  while (Result >= 0) and (FNames[Result] <> Service) do
    Result := Result - 1;
end;

function TGrpcHealth.StatusOf(const Service: string): Integer;
var
  i: Integer;
begin
  i := Find(Service);
  if i < 0 then
    Result := HealthCheckResponse_SERVICE_UNKNOWN
  else if FServing[i] then
    Result := HealthCheckResponse_SERVING
  else
    Result := HealthCheckResponse_NOT_SERVING;
end;

procedure TGrpcHealth.SetStatus(const Service: string; Serving: Boolean);
var
  i: Integer;
begin
  pas_mutex_lock(FLock);
  i := Find(Service);
  if i < 0 then
  begin
    i := Length(FNames);
    SetLength(FNames, i + 1);
    SetLength(FServing, i + 1);
    FNames[i] := Service;
  end;
  FServing[i] := Serving;
  pas_waitq_broadcast(FChange);
  pas_mutex_unlock(FLock);
end;

procedure TGrpcHealth.SetAll(Serving: Boolean);
var
  i: Integer;
begin
  pas_mutex_lock(FLock);
  for i := 0 to High(FServing) do
    FServing[i] := Serving;
  pas_waitq_broadcast(FChange);
  pas_mutex_unlock(FLock);
end;

function TGrpcHealth.Check(ACall: TGrpcServerCall; ARequest: THealthCheckRequest;
                           AReply: THealthCheckResponse): async;
begin
  pas_mutex_lock(FLock);
  AReply.Status := StatusOf(ARequest.Service);
  pas_mutex_unlock(FLock);
  if AReply.Status = HealthCheckResponse_SERVICE_UNKNOWN then
    raise EGrpcError.Create(gsNotFound, 'there is no service "' + ARequest.Service + '"');
end;

function TGrpcHealth.List(ACall: TGrpcServerCall; ARequest: THealthListRequest;
                          AReply: THealthListResponse): async;
var
  i: Integer;
begin
  pas_mutex_lock(FLock);
  try
    if Length(FNames) > MaxListed then
      raise EGrpcError.Create(gsResourceExhausted, 'there are too many services to list');
    SetLength(AReply.Statuses, Length(FNames));
    for i := 0 to High(FNames) do
    begin
      AReply.Statuses[i] := THealthListResponse_StatusesEntry.Create;
      AReply.Statuses[i].Key := FNames[i];
      AReply.Statuses[i].Value := THealthCheckResponse.Create;
      AReply.Statuses[i].Value.Status := StatusOf(FNames[i]);
    end;
  finally
    pas_mutex_unlock(FLock);
  end;
end;

function TGrpcHealth.Watch(AStream: THealth_WatchServerStream;
                           ARequest: THealthCheckRequest): async;
var
  a: THealthCheckResponse owned;
  last: Integer;
begin
  a := THealthCheckResponse.Create;
  last := -1;
  { until the client goes: a wait is cancelled then }
  while true do
  begin
    pas_mutex_lock(FLock);
    try
      a.Status := StatusOf(ARequest.Service);
      while a.Status = last do
      begin
        pas_waitq_wait(FChange, FLock);
        a.Status := StatusOf(ARequest.Service);
      end;
    finally
      pas_mutex_unlock(FLock);
    end;
    last := a.Status;
    AStream.Send(a);
  end;
end;
{$ENDIF}
end.
