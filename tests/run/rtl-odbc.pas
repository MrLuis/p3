{ p3's Odbc unit against the driver manager alone (no driver needed): an
  environment and connection can be made and freed, the driver manager answers
  SQLSTATE IM002 for a data source that does not exist and 08003 for a call on
  a connection that is not open, and the diagnostics, the strings and UTF-16
  text conversions work. Only the SQLSTATE is shown: the messages are the
  driver manager's own.
  REQUIRES: odbc
  RUN: %p3 --mode=objfpc %odbc-L %s -o %t
  RUN: %t | diff - %S/rtl-odbc.expected
  RUN: %p3 --mode=objfpc -O2 %odbc-L %s -o %t.O2
  RUN: %t.O2 | diff - %S/rtl-odbc.expected
}
program rtlodbc;
{$H+}
uses sysutils, odbc;

procedure Utf(const s: string);
var
  w: TOdbcWide;
  i: longint;
  line: string;
begin
  w := OdbcToWide(s);
  line := '';
  for i := 0 to Length(w) - 2 do
    line := line + IntToHex(w[i], 4) + ' ';
  writeln(line, '| units ', Length(w) - 1, ' | back [', OdbcFromWide(w, Length(w) - 1), ']');
end;

var
  env, dbc, stmt: SQLHANDLE;
  rc: SQLRETURN;
  server: TOdbcWide;
  info: TOdbcWide;
  ver: SQLINTEGER;
  len: SQLSMALLINT;
  out: string;
  count: longint;
  name, desc: TOdbcWide;
  nlen, dlen: SQLSMALLINT;
begin
  { UTF-8 to UTF-16 and back }
  Utf('abc');
  Utf('caf' + #$C3#$A9);
  Utf(#$E2#$82#$AC + '5');
  Utf(#$F0#$9F#$98#$80);
  Utf(#$FF + 'x' + #$C3);
  Utf(#$ED#$A0#$80);
  Utf('');

  { the environment }
  env := nil;
  rc := SQLAllocHandle(SQL_HANDLE_ENV, nil, env);
  writeln('alloc env ', SQL_SUCCEEDED(rc), ' ', env <> nil);
  rc := SQLSetEnvAttrInt(env, SQL_ATTR_ODBC_VERSION, SQL_OV_ODBC3, 0);
  writeln('set version ', SQL_SUCCEEDED(rc));
  ver := 0;
  unsafe
  rc := SQLGetEnvAttr(env, SQL_ATTR_ODBC_VERSION, @ver, 0, nil);
  end;
  writeln('version ', SQL_SUCCEEDED(rc), ' ', ver);

  { the drivers and data sources listed (what is installed varies) }
  SetLength(name, 256);
  SetLength(desc, 256);
  count := 0;
  unsafe
  rc := SQLDriversW(env, SQL_FETCH_FIRST, @name[0], 255, @nlen, @desc[0], 255, @dlen);
  while SQL_SUCCEEDED(rc) do
  begin
    count := count + 1;
    rc := SQLDriversW(env, SQL_FETCH_NEXT, @name[0], 255, @nlen, @desc[0], 255, @dlen);
  end;
  end;
  writeln('drivers end ', rc = SQL_NO_DATA, ' ', count >= 0);
  unsafe
  rc := SQLDataSourcesW(env, SQL_FETCH_FIRST, @name[0], 255, @nlen, @desc[0], 255, @dlen);
  end;
  writeln('data sources ', (rc = SQL_NO_DATA) or SQL_SUCCEEDED(rc));

  { a connection that is not open }
  dbc := nil;
  rc := SQLAllocHandle(SQL_HANDLE_DBC, env, dbc);
  writeln('alloc dbc ', SQL_SUCCEEDED(rc), ' ', dbc <> nil);
  SetLength(info, 64);
  unsafe
  rc := SQLGetInfoW(dbc, SQL_DBMS_NAME, @info[0], 128, @len);
  end;
  writeln('info before connect ', rc = SQL_ERROR, ' ', OdbcSqlState(SQL_HANDLE_DBC, dbc));
  stmt := nil;
  rc := SQLAllocHandle(SQL_HANDLE_STMT, dbc, stmt);
  writeln('stmt on a closed connection ', rc = SQL_ERROR, ' ', OdbcSqlState(SQL_HANDLE_DBC, dbc));

  { a data source that does not exist }
  server := OdbcToWide('p3-no-such-data-source');
  unsafe
  rc := SQLConnectW(dbc, @server[0], SQL_NTS, nil, 0, nil, 0);
  end;
  writeln('connect ', rc = SQL_ERROR, ' ', OdbcSqlState(SQL_HANDLE_DBC, dbc));
  writeln('diag has the state ', Pos('[IM002] ', OdbcDiag(SQL_HANDLE_DBC, dbc)) = 1);
  rc := OdbcDriverConnect(dbc, 'DSN=p3-no-such-data-source', out);
  writeln('driver connect ', rc = SQL_ERROR, ' [', out, '] ',
          OdbcSqlState(SQL_HANDLE_DBC, dbc));

  { a handle with no diagnostics }
  writeln('no diag [', OdbcDiag(SQL_HANDLE_ENV, env), '] [',
          OdbcSqlState(SQL_HANDLE_ENV, env), ']');

  rc := SQLFreeHandle(SQL_HANDLE_DBC, dbc);
  writeln('free dbc ', SQL_SUCCEEDED(rc));
  rc := SQLFreeHandle(SQL_HANDLE_ENV, env);
  writeln('free env ', SQL_SUCCEEDED(rc));
  writeln('SQL_SUCCEEDED ', SQL_SUCCEEDED(0), SQL_SUCCEEDED(1), SQL_SUCCEEDED(100),
          SQL_SUCCEEDED(-1), SQL_SUCCEEDED(-2));
end.
