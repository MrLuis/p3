unit odbcdb;
{ A small layer over the RTL's odbc unit: one connection with one statement,
  parameters bound by position, columns read by position. Errors are
  EOdbcError, with the SQLSTATE and the driver's message.

  ODBC keeps pointers to what is bound until the statement is done with
  them, so the values of the parameters live in the object (Bind* fill a
  slot, Execute sends them) and not in the caller's variables. }
{$H+}

interface

uses sysutils, odbc;

type
  EOdbcError = class(Exception)
  public
    State: string;
  end;

  TOdbcDb = class
  private
    env, dbc, stmt: SQLHANDLE;
    connected: boolean;
    { the parameters: slot n is parameter n }
    pText: array[1..8] of TOdbcWide;
    pInt: array[1..8] of int64;
    pReal: array[1..8] of double;
    pInd: array[1..8] of SQLLEN;
    pKind: array[1..8] of longint; { 0 unused, 1 int, 2 real, 3 text }
    nParams: longint;
    lastNull: boolean;
    procedure Fail(handleType: SQLSMALLINT; handle: SQLHANDLE; rc: SQLRETURN);
    procedure Check(handleType: SQLSMALLINT; handle: SQLHANDLE; rc: SQLRETURN);
    procedure ClearParams;
    procedure FreeHandles;
  public
    constructor Open(const ConnectionString: string);
    destructor Destroy; override;

    { statements }
    procedure Exec(const Sql: string);      { no parameters, no result }
    procedure Prepare(const Sql: string);   { parameters are ? marks }
    procedure BindInt(Index: longint; Value: int64);
    procedure BindReal(Index: longint; Value: double);
    procedure BindText(Index: longint; const Value: string);
    procedure BindNull(Index: longint);
    procedure Execute;
    { the rows of a result }
    function Fetch: boolean;                { false after the last row }
    function ColumnCount: longint;
    function ColumnName(Col: longint): string;
    function GetInt(Col: longint): int64;
    function GetReal(Col: longint): double;
    function GetText(Col: longint): string;
    procedure CloseCursor;
    { whether the last Get* found NULL (a column is read once per row) }
    property WasNull: boolean read lastNull;

    { transactions: autocommit is on until BeginTrans, and back on after Commit
      or Rollback }
    procedure BeginTrans;
    procedure Commit;
    procedure Rollback;
  end;

{ The installed drivers and the data sources, one per line. }
function OdbcDriverList: string;
function OdbcSourceList: string;

implementation

procedure RaiseOdbc(const State, Msg: string);
var
  e: EOdbcError;
begin
  e := EOdbcError.Create(Msg);
  e.State := State;
  raise e;
end;

function OdbcDriverList: string;
var
  env: SQLHANDLE;
  desc, attr: TOdbcWide;
  dl, al: SQLSMALLINT;
  dir: SQLUSMALLINT;
begin
  Result := '';
  SetLength(desc, 512);
  SetLength(attr, 512);
  env := nil;
  if not SQL_SUCCEEDED(SQLAllocHandle(SQL_HANDLE_ENV, nil, env)) then
    exit;
  SQLSetEnvAttrInt(env, SQL_ATTR_ODBC_VERSION, SQL_OV_ODBC3, 0);
  dir := SQL_FETCH_FIRST;
  unsafe
    while SQL_SUCCEEDED(SQLDriversW(env, dir, @desc[0], 512, @dl, @attr[0], 512, @al)) do
    begin
      Result := Result + OdbcFromWide(desc, dl) + LineEnding;
      dir := SQL_FETCH_NEXT;
    end;
  end;
  SQLFreeHandle(SQL_HANDLE_ENV, env);
end;

function OdbcSourceList: string;
var
  env: SQLHANDLE;
  name, desc: TOdbcWide;
  nl, dl: SQLSMALLINT;
  dir: SQLUSMALLINT;
begin
  Result := '';
  SetLength(name, 512);
  SetLength(desc, 512);
  env := nil;
  if not SQL_SUCCEEDED(SQLAllocHandle(SQL_HANDLE_ENV, nil, env)) then
    exit;
  SQLSetEnvAttrInt(env, SQL_ATTR_ODBC_VERSION, SQL_OV_ODBC3, 0);
  dir := SQL_FETCH_FIRST;
  unsafe
    while SQL_SUCCEEDED(SQLDataSourcesW(env, dir, @name[0], 512, @nl, @desc[0], 512, @dl)) do
    begin
      Result := Result + OdbcFromWide(name, nl) + ' (' + OdbcFromWide(desc, dl) + ')' + LineEnding;
      dir := SQL_FETCH_NEXT;
    end;
  end;
  SQLFreeHandle(SQL_HANDLE_ENV, env);
end;

procedure TOdbcDb.Fail(handleType: SQLSMALLINT; handle: SQLHANDLE; rc: SQLRETURN);
begin
  RaiseOdbc(OdbcSqlState(handleType, handle), OdbcDiag(handleType, handle));
end;

procedure TOdbcDb.Check(handleType: SQLSMALLINT; handle: SQLHANDLE; rc: SQLRETURN);
begin
  if not SQL_SUCCEEDED(rc) then
    Fail(handleType, handle, rc);
end;

constructor TOdbcDb.Open(const ConnectionString: string);
var
  outStr: string;
begin
  env := nil;
  dbc := nil;
  stmt := nil;
  connected := false;
  lastNull := false;
  if not SQL_SUCCEEDED(SQLAllocHandle(SQL_HANDLE_ENV, nil, env)) then
    RaiseOdbc('', 'cannot allocate an ODBC environment');
  try
    Check(SQL_HANDLE_ENV, env,
          SQLSetEnvAttrInt(env, SQL_ATTR_ODBC_VERSION, SQL_OV_ODBC3, 0));
    Check(SQL_HANDLE_ENV, env, SQLAllocHandle(SQL_HANDLE_DBC, env, dbc));
    Check(SQL_HANDLE_DBC, dbc, OdbcDriverConnect(dbc, ConnectionString, outStr));
    connected := true;
    Check(SQL_HANDLE_DBC, dbc, SQLAllocHandle(SQL_HANDLE_STMT, dbc, stmt));
  except
    FreeHandles; { the constructor failed: free what it made }
    raise;
  end;
end;

procedure TOdbcDb.FreeHandles;
begin
  if stmt <> nil then
    SQLFreeHandle(SQL_HANDLE_STMT, stmt);
  if connected then
    SQLDisconnect(dbc);
  if dbc <> nil then
    SQLFreeHandle(SQL_HANDLE_DBC, dbc);
  if env <> nil then
    SQLFreeHandle(SQL_HANDLE_ENV, env);
  stmt := nil;
  dbc := nil;
  env := nil;
  connected := false;
end;

destructor TOdbcDb.Destroy;
begin
  FreeHandles;
  inherited Destroy;
end;

procedure TOdbcDb.ClearParams;
var
  i: longint;
begin
  for i := 1 to 8 do
    pKind[i] := 0;
  nParams := 0;
  SQLFreeStmt(stmt, SQL_RESET_PARAMS);
end;

procedure TOdbcDb.Exec(const Sql: string);
begin
  Check(SQL_HANDLE_STMT, stmt, OdbcExecDirect(stmt, Sql));
  SQLFreeStmt(stmt, SQL_CLOSE);
end;

procedure TOdbcDb.Prepare(const Sql: string);
begin
  SQLFreeStmt(stmt, SQL_CLOSE);
  ClearParams;
  Check(SQL_HANDLE_STMT, stmt, OdbcPrepare(stmt, Sql));
end;

procedure TOdbcDb.BindInt(Index: longint; Value: int64);
begin
  pInt[Index] := Value;
  pInd[Index] := 8;
  pKind[Index] := 1;
  if Index > nParams then
    nParams := Index;
end;

procedure TOdbcDb.BindReal(Index: longint; Value: double);
begin
  pReal[Index] := Value;
  pInd[Index] := 8;
  pKind[Index] := 2;
  if Index > nParams then
    nParams := Index;
end;

procedure TOdbcDb.BindText(Index: longint; const Value: string);
begin
  pText[Index] := OdbcToWide(Value); { UTF-16 and a terminating zero unit }
  pInd[Index] := (Length(pText[Index]) - 1) * 2;
  pKind[Index] := 3;
  if Index > nParams then
    nParams := Index;
end;

procedure TOdbcDb.BindNull(Index: longint);
begin
  { a NULL needs only its indicator; the type is a placeholder }
  pInd[Index] := SQL_NULL_DATA;
  pKind[Index] := 4;
  if Index > nParams then
    nParams := Index;
end;

procedure TOdbcDb.Execute;
var
  i: longint;
  rc: SQLRETURN;
begin
  rc := SQL_SUCCESS;
  unsafe
    for i := 1 to nParams do
    begin
      case pKind[i] of
        1: rc := SQLBindParameter(stmt, i, SQL_PARAM_INPUT, SQL_C_SBIGINT, SQL_BIGINT,
                                  0, 0, @pInt[i], 8, @pInd[i]);
        2: rc := SQLBindParameter(stmt, i, SQL_PARAM_INPUT, SQL_C_DOUBLE, SQL_DOUBLE,
                                  0, 0, @pReal[i], 8, @pInd[i]);
        3: rc := SQLBindParameter(stmt, i, SQL_PARAM_INPUT, SQL_C_WCHAR, SQL_WVARCHAR,
                                  Length(pText[i]) - 1, 0, @pText[i][0],
                                  Length(pText[i]) * 2, @pInd[i]);
        4: rc := SQLBindParameter(stmt, i, SQL_PARAM_INPUT, SQL_C_CHAR, SQL_VARCHAR,
                                  1, 0, nil, 0, @pInd[i]);
      end;
      Check(SQL_HANDLE_STMT, stmt, rc);
    end;
  end;
  Check(SQL_HANDLE_STMT, stmt, SQLExecute(stmt));
end;

function TOdbcDb.Fetch: boolean;
var
  rc: SQLRETURN;
begin
  rc := SQLFetch(stmt);
  if rc = SQL_NO_DATA then
    exit(false);
  Check(SQL_HANDLE_STMT, stmt, rc);
  Result := true;
end;

function TOdbcDb.ColumnCount: longint;
var
  n: SQLSMALLINT;
begin
  n := 0;
  unsafe
    Check(SQL_HANDLE_STMT, stmt, SQLNumResultCols(stmt, @n));
  end;
  Result := n;
end;

function TOdbcDb.ColumnName(Col: longint): string;
begin
  Result := OdbcColumnName(stmt, Col);
end;

function TOdbcDb.GetInt(Col: longint): int64;
var
  v: int64;
  ind: SQLLEN;
begin
  v := 0;
  ind := 0;
  unsafe
    Check(SQL_HANDLE_STMT, stmt, SQLGetData(stmt, Col, SQL_C_SBIGINT, @v, 8, @ind));
  end;
  lastNull := ind = SQL_NULL_DATA;
  Result := v;
end;

function TOdbcDb.GetReal(Col: longint): double;
var
  v: double;
  ind: SQLLEN;
begin
  v := 0;
  ind := 0;
  unsafe
    Check(SQL_HANDLE_STMT, stmt, SQLGetData(stmt, Col, SQL_C_DOUBLE, @v, 8, @ind));
  end;
  lastNull := ind = SQL_NULL_DATA;
  Result := v;
end;

function TOdbcDb.GetText(Col: longint): string;
var
  s: string;
  nul: boolean;
begin
  Check(SQL_HANDLE_STMT, stmt, OdbcGetString(stmt, Col, s, nul));
  lastNull := nul;
  if nul then
    Result := ''
  else
    Result := s;
end;

procedure TOdbcDb.CloseCursor;
begin
  SQLFreeStmt(stmt, SQL_CLOSE);
end;

procedure TOdbcDb.BeginTrans;
begin
  Check(SQL_HANDLE_DBC, dbc,
        SQLSetConnectAttrIntW(dbc, SQL_ATTR_AUTOCOMMIT, SQL_AUTOCOMMIT_OFF, 0));
end;

procedure TOdbcDb.Commit;
begin
  Check(SQL_HANDLE_DBC, dbc, SQLEndTran(SQL_HANDLE_DBC, dbc, SQL_COMMIT));
  Check(SQL_HANDLE_DBC, dbc,
        SQLSetConnectAttrIntW(dbc, SQL_ATTR_AUTOCOMMIT, SQL_AUTOCOMMIT_ON, 0));
end;

procedure TOdbcDb.Rollback;
begin
  Check(SQL_HANDLE_DBC, dbc, SQLEndTran(SQL_HANDLE_DBC, dbc, SQL_ROLLBACK));
  Check(SQL_HANDLE_DBC, dbc,
        SQLSetConnectAttrIntW(dbc, SQL_ATTR_AUTOCOMMIT, SQL_AUTOCOMMIT_ON, 0));
end;

end.
