program odbcdemo;
{ A small ODBC demo: a people table created in the database the connection
  string names, filled in a transaction, queried with parameters, updated,
  rolled back once, and dropped at the end.

    odbc [CONNECTION-STRING] [REGION]

  CONNECTION-STRING is an ODBC connection string, such as
  "DSN=sales;UID=me;PWD=secret" or "DRIVER=<driver>;Database=people.db"; it
  defaults to the environment variable ODBC_CONNECTION. Without one the
  program lists the drivers and data sources it can see. REGION defaults to
  north. The SQL is plain enough for SQLite, PostgreSQL, MySQL and SQL
  Server; the table is called p3_people. }
{$H+}
uses sysutils, odbcdb;

var
  Db: TOdbcDb;
  Conn, Region: string;

procedure Usage;
begin
  Writeln('usage: odbc CONNECTION-STRING [REGION]');
  Writeln('       (or set ODBC_CONNECTION)');
  Writeln;
  Writeln('Drivers:');
  Write(OdbcDriverList);
  Writeln('Data sources:');
  Write(OdbcSourceList);
end;

procedure Seed;
begin
  Db.BeginTrans;
  try
    Db.Prepare('INSERT INTO p3_people (id, name, region, balance) VALUES (?, ?, ?, ?)');
    Db.BindInt(1, 1);  Db.BindText(2, 'Ann');  Db.BindText(3, 'north'); Db.BindReal(4, 1200.50);
    Db.Execute;
    Db.BindInt(1, 2);  Db.BindText(2, 'Bo');   Db.BindText(3, 'north'); Db.BindReal(4, 850.00);
    Db.Execute;
    Db.BindInt(1, 3);  Db.BindText(2, 'Cy');   Db.BindText(3, 'south'); Db.BindReal(4, 400.00);
    Db.Execute;
    Db.BindInt(1, 4);  Db.BindText(2, 'Zo' + #$C3#$AB); Db.BindText(3, 'west'); Db.BindReal(4, 2100.00);
    Db.Execute;
    Db.BindInt(1, 5);  Db.BindText(2, 'Mia');  Db.BindText(3, 'south'); Db.BindNull(4);
    Db.Execute;
    Db.Commit;
  except
    Db.Rollback;
    raise;
  end;
end;

procedure ShowEveryone;
var
  balance: double;
begin
  Db.Prepare('SELECT name, region, balance FROM p3_people ORDER BY region, name');
  Db.Execute;
  Writeln('Everyone');
  Writeln('name':12, 'region':9, 'balance':12);
  while Db.Fetch do
  begin
    Write(Db.GetText(1):12, Db.GetText(2):9);
    balance := Db.GetReal(3);
    if Db.WasNull then
      Writeln('n/a':12)
    else
      Writeln(balance:12:2);
  end;
  Db.CloseCursor;
end;

function CountPeople: int64;
begin
  Db.Prepare('SELECT COUNT(*) FROM p3_people');
  Db.Execute;
  Db.Fetch;
  Result := Db.GetInt(1);
  Db.CloseCursor;
end;

procedure ShowRegion(const Region: string);
var
  total, balance: double;
  n: longint;
begin
  Db.Prepare('SELECT name, balance FROM p3_people WHERE region = ? AND balance IS NOT NULL ' +
             'ORDER BY balance DESC');
  Db.BindText(1, Region);
  Db.Execute;
  Writeln;
  Writeln('People in ', Region);
  total := 0;
  n := 0;
  while Db.Fetch do
  begin
    balance := Db.GetReal(2);
    Writeln(Db.GetText(1):12, balance:12:2);
    total := total + balance;
    n := n + 1;
  end;
  Db.CloseCursor;
  Writeln('  total: ', total:0:2, ' over ', n, ' person(s)');
end;

procedure RaiseRegion(const Region: string; Percent: double);
begin
  Db.Prepare('UPDATE p3_people SET balance = balance * ? WHERE region = ?');
  Db.BindReal(1, 1 + Percent / 100);
  Db.BindText(2, Region);
  Db.Execute;
  Db.CloseCursor;
end;

{ A row inserted and rolled back is not there afterwards. }
procedure TryRollback;
var
  before: int64;
begin
  before := CountPeople;
  Db.BeginTrans;
  Db.Prepare('INSERT INTO p3_people (id, name, region, balance) VALUES (?, ?, ?, ?)');
  Db.BindInt(1, 99);
  Db.BindText(2, 'Temp');
  Db.BindText(3, 'north');
  Db.BindReal(4, 1);
  Db.Execute;
  Db.CloseCursor;
  Writeln;
  Writeln('Rows: ', before, ', inside the transaction: ', CountPeople);
  Db.Rollback;
  Writeln('After the rollback: ', CountPeople);
end;

{ A statement the database rejects is an EOdbcError with the SQLSTATE. }
procedure TryError;
begin
  try
    Db.Exec('SELECT nothing FROM p3_nowhere');
  except
    on E: EOdbcError do
    begin
      Writeln;
      Writeln('A bad statement: SQLSTATE ', E.State);
      Writeln('  ', E.Message);
    end;
  end;
end;

procedure Run;
begin
  try
    Db.Exec('DROP TABLE p3_people'); { left from an earlier run }
  except
    on EOdbcError do ;
  end;
  Db.Exec('CREATE TABLE p3_people (id INTEGER, name VARCHAR(40), ' +
          'region VARCHAR(20), balance DOUBLE PRECISION)');
  try
    Seed;
    ShowEveryone;
    ShowRegion(Region);
    RaiseRegion(Region, 10);
    Writeln;
    Writeln('After a 10% raise in ', Region);
    ShowRegion(Region);
    TryRollback;
    TryError;
  finally
    Db.Exec('DROP TABLE p3_people');
  end;
end;

begin
  Conn := GetEnvironmentVariable('ODBC_CONNECTION');
  if ParamCount >= 1 then
    Conn := ParamStr(1);
  Region := 'north';
  if ParamCount >= 2 then
    Region := ParamStr(2);
  if Conn = '' then
  begin
    Usage;
    Halt(1);
  end;
  try
    Db := TOdbcDb.Open(Conn);
    try
      Run;
    finally
      Db.Free;
    end;
  except
    on E: EOdbcError do
    begin
      Writeln('ODBC error: ', E.Message);
      Halt(2);
    end;
  end;
end.
