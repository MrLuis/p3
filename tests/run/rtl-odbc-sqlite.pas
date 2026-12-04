{ p3's Odbc unit with a driver: SQLite's ODBC driver, through the driver
  manager. Prepared statements with bound parameters (64-bit integers, UTF-16
  text, doubles, NULL), rows read with SQLBindCol and SQLGetData and
  OdbcGetString (a value longer than one buffer), column names, the row
  count, a transaction rolled back, a statement that fails. The driver is
  named in the connection string by its file; ODBCSYSINI points at the
  test's own directory so that no configuration of the machine is read.
  REQUIRES: odbc-sqlite
  RUN: rm -rf %t.d && mkdir -p %t.d
  RUN: %p3 --mode=objfpc %odbc-L %s -o %t.d/a
  RUN: env ODBCSYSINI=%t.d ODBCINI=%t.d/odbc.ini "P3_ODBC_CONN=DRIVER=%odbc-sqlite-driver;Database=%t.d/test.db" %t.d/a | diff - %S/rtl-odbc-sqlite.expected
  RUN: %p3 --mode=objfpc -O2 %odbc-L %s -o %t.d/b
  RUN: rm -f %t.d/test.db
  RUN: env ODBCSYSINI=%t.d ODBCINI=%t.d/odbc.ini "P3_ODBC_CONN=DRIVER=%odbc-sqlite-driver;Database=%t.d/test.db" %t.d/b | diff - %S/rtl-odbc-sqlite.expected
}
program rtlodbcsqlite;
{$H+}
uses sysutils, odbc;

var
  env, dbc, stmt: SQLHANDLE;

procedure Check(const what: string; rc: SQLRETURN; h: SQLSMALLINT; handle: SQLHANDLE);
begin
  if not SQL_SUCCEEDED(rc) then
  begin
    writeln('FAILED ', what, ': ', OdbcDiag(h, handle));
    halt(1);
  end;
end;

procedure Exec(const sql: string);
begin
  Check(sql, OdbcExecDirect(stmt, sql), SQL_HANDLE_STMT, stmt);
  Check('close', SQLFreeStmt(stmt, SQL_CLOSE), SQL_HANDLE_STMT, stmt);
end;

function CountRows: int64;
var
  n, ind: SQLLEN;
begin
  Check('count', OdbcExecDirect(stmt, 'select count(*) from item'), SQL_HANDLE_STMT, stmt);
  Check('bind', SQLFetch(stmt), SQL_HANDLE_STMT, stmt);
  n := 0;
  ind := 0;
  unsafe
  Check('get', SQLGetData(stmt, 1, SQL_C_SBIGINT, @n, 8, @ind), SQL_HANDLE_STMT, stmt);
  end;
  Check('close', SQLFreeStmt(stmt, SQL_CLOSE), SQL_HANDLE_STMT, stmt);
  CountRows := n;
end;

{ insert one row with bound parameters }
procedure Insert(id: int64; const name: string; price: double; isNull: boolean;
                 const note: string);
var
  idInd, nameInd, priceInd, noteInd: SQLLEN;
  nameW, noteW: TOdbcWide;
begin
  nameW := OdbcToWide(name);
  noteW := OdbcToWide(note);
  idInd := 8;
  nameInd := (Length(nameW) - 1) * 2;
  priceInd := 8;
  if isNull then
    noteInd := SQL_NULL_DATA
  else
    noteInd := (Length(noteW) - 1) * 2;
  Check('prepare', OdbcPrepare(stmt, 'insert into item(id, name, price, note) values (?, ?, ?, ?)'),
        SQL_HANDLE_STMT, stmt);
  unsafe
  Check('bind 1', SQLBindParameter(stmt, 1, SQL_PARAM_INPUT, SQL_C_SBIGINT, SQL_BIGINT, 0, 0,
        @id, 8, @idInd), SQL_HANDLE_STMT, stmt);
  Check('bind 2', SQLBindParameter(stmt, 2, SQL_PARAM_INPUT, SQL_C_WCHAR, SQL_WVARCHAR,
        Length(nameW), 0, @nameW[0], Length(nameW) * 2, @nameInd), SQL_HANDLE_STMT, stmt);
  Check('bind 3', SQLBindParameter(stmt, 3, SQL_PARAM_INPUT, SQL_C_DOUBLE, SQL_DOUBLE, 0, 0,
        @price, 8, @priceInd), SQL_HANDLE_STMT, stmt);
  Check('bind 4', SQLBindParameter(stmt, 4, SQL_PARAM_INPUT, SQL_C_WCHAR, SQL_WVARCHAR,
        Length(noteW), 0, @noteW[0], Length(noteW) * 2, @noteInd), SQL_HANDLE_STMT, stmt);
  Check('execute', SQLExecute(stmt), SQL_HANDLE_STMT, stmt);
  end;
  Check('reset', SQLFreeStmt(stmt, SQL_RESET_PARAMS), SQL_HANDLE_STMT, stmt);
  Check('close', SQLFreeStmt(stmt, SQL_CLOSE), SQL_HANDLE_STMT, stmt);
end;

var
  conn, outStr, s, big: string;
  rc: SQLRETURN;
  cols: SQLSMALLINT;
  i: longint;
  price: double;
  idv: int64;
  idInd, nameInd, priceInd, rows: SQLLEN;
  nameBuf: TOdbcWide;
  isNull: boolean;
begin
  conn := GetEnvironmentVariable('P3_ODBC_CONN');
  env := nil;
  Check('env', SQLAllocHandle(SQL_HANDLE_ENV, nil, env), SQL_HANDLE_ENV, env);
  Check('version', SQLSetEnvAttrInt(env, SQL_ATTR_ODBC_VERSION, SQL_OV_ODBC3, 0),
        SQL_HANDLE_ENV, env);
  dbc := nil;
  Check('dbc', SQLAllocHandle(SQL_HANDLE_DBC, env, dbc), SQL_HANDLE_DBC, dbc);
  Check('connect', OdbcDriverConnect(dbc, conn, outStr), SQL_HANDLE_DBC, dbc);
  writeln('connected ', outStr <> '');
  stmt := nil;
  Check('stmt', SQLAllocHandle(SQL_HANDLE_STMT, dbc, stmt), SQL_HANDLE_STMT, stmt);

  Exec('create table item(id integer primary key, name text, price real, note text)');
  Check('autocommit off', SQLSetConnectAttrIntW(dbc, SQL_ATTR_AUTOCOMMIT, SQL_AUTOCOMMIT_OFF, 0),
        SQL_HANDLE_DBC, dbc);

  { rows: a 64-bit key, text beyond ASCII, a double, a NULL }
  Insert(1, 'plain', 1.5, true, '');
  Insert(1099511627777, 'caf' + #$C3#$A9 + ' ' + #$E2#$82#$AC + ' ' + #$F0#$9F#$98#$80, 2.25, false, 'a note');
  Insert(3, 'third', -0.125, true, '');
  big := '';
  for i := 1 to 3000 do
    big := big + chr(ord('a') + i mod 26);
  Insert(4, 'long', 4, false, big);
  Check('commit', SQLEndTran(SQL_HANDLE_DBC, dbc, SQL_COMMIT), SQL_HANDLE_DBC, dbc);
  writeln('rows ', CountRows);

  { read with SQLBindCol }
  SetLength(nameBuf, 64);
  Check('select', OdbcExecDirect(stmt, 'select id, name, price from item order by id'),
        SQL_HANDLE_STMT, stmt);
  Check('cols', SQLNumResultCols(stmt, @cols), SQL_HANDLE_STMT, stmt);
  write('columns ', cols, ':');
  for i := 1 to cols do
    write(' ', OdbcColumnName(stmt, i));
  writeln;
  idv := 0;
  price := 0;
  idInd := 0;
  nameInd := 0;
  priceInd := 0;
  unsafe
  Check('bind id', SQLBindCol(stmt, 1, SQL_C_SBIGINT, @idv, 8, @idInd), SQL_HANDLE_STMT, stmt);
  Check('bind name', SQLBindCol(stmt, 2, SQL_C_WCHAR, @nameBuf[0], 63 * 2, @nameInd),
        SQL_HANDLE_STMT, stmt);
  Check('bind price', SQLBindCol(stmt, 3, SQL_C_DOUBLE, @price, 8, @priceInd),
        SQL_HANDLE_STMT, stmt);
  end;
  while SQLFetch(stmt) = SQL_SUCCESS do
    writeln(idv, ' [', OdbcFromWide(nameBuf, nameInd div 2), '] ', FloatToStr(price),
            ' ', idInd, ' ', nameInd, ' ', priceInd);
  Check('unbind', SQLFreeStmt(stmt, SQL_UNBIND), SQL_HANDLE_STMT, stmt);
  Check('close', SQLFreeStmt(stmt, SQL_CLOSE), SQL_HANDLE_STMT, stmt);

  { read with SQLGetData: NULL, a short note, a note over several pieces }
  Check('select', OdbcExecDirect(stmt, 'select id, note from item order by id'),
        SQL_HANDLE_STMT, stmt);
  while SQLFetch(stmt) = SQL_SUCCESS do
  begin
    rc := OdbcGetString(stmt, 2, s, isNull);
    Check('get', rc, SQL_HANDLE_STMT, stmt);
    if isNull then
      writeln('note is NULL')
    else if Length(s) > 100 then
      writeln('note of ', Length(s), ' characters, ends [', Copy(s, Length(s) - 4, 5), '], same as sent ', s = big)
    else
      writeln('note [', s, ']');
  end;
  Check('close', SQLFreeStmt(stmt, SQL_CLOSE), SQL_HANDLE_STMT, stmt);

  { a transaction rolled back, a row count }
  Insert(5, 'gone', 0, true, '');
  writeln('rows before rollback ', CountRows);
  Check('rollback', SQLEndTran(SQL_HANDLE_DBC, dbc, SQL_ROLLBACK), SQL_HANDLE_DBC, dbc);
  writeln('rows after rollback ', CountRows);
  Check('update', OdbcExecDirect(stmt, 'update item set price = price + 1 where id < 4'),
        SQL_HANDLE_STMT, stmt);
  rows := -1;
  Check('rowcount', SQLRowCount(stmt, @rows), SQL_HANDLE_STMT, stmt);
  writeln('updated ', rows);
  Check('close', SQLFreeStmt(stmt, SQL_CLOSE), SQL_HANDLE_STMT, stmt);

  { a statement that fails }
  rc := OdbcExecDirect(stmt, 'select nothing from nowhere');
  writeln('bad statement ', rc = SQL_ERROR, ' ', Length(OdbcDiag(SQL_HANDLE_STMT, stmt)) > 0);

  Check('commit', SQLEndTran(SQL_HANDLE_DBC, dbc, SQL_COMMIT), SQL_HANDLE_DBC, dbc);
  Check('free stmt', SQLFreeHandle(SQL_HANDLE_STMT, stmt), SQL_HANDLE_STMT, stmt);
  Check('disconnect', SQLDisconnect(dbc), SQL_HANDLE_DBC, dbc);
  Check('free dbc', SQLFreeHandle(SQL_HANDLE_DBC, dbc), SQL_HANDLE_DBC, dbc);
  Check('free env', SQLFreeHandle(SQL_HANDLE_ENV, env), SQL_HANDLE_ENV, env);
  writeln('done');
end.
