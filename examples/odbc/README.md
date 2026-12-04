# odbc

A small ODBC demo written in Pascal: the driver manager's API comes from the
RTL's `odbc` unit (`cdecl; external 'odbc'`, so the build links `-lodbc`, or
`odbc32` on Windows), and a unit wraps one connection with one statement:
parameters bound by position, columns read by position, errors raised as
`EOdbcError` with the SQLSTATE. The program creates a `p3_people` table in
whatever database the connection string names, fills it in a transaction,
queries it with parameters, updates it, rolls one insert back, shows a failing
statement, and drops the table.

```sh
cd examples/odbc
../p3                                   # builds bin/odbc
bin/odbc "DRIVER=/usr/lib/x86_64-linux-gnu/odbc/libsqlite3odbc.so;Database=people.db" south
bin/odbc "DSN=sales;UID=me;PWD=secret"  # a data source of odbc.ini
ODBC_CONNECTION="DSN=sales" bin/odbc    # the same, from the environment
bin/odbc                                # lists the drivers and data sources it sees
```

```
odbc [CONNECTION-STRING] [REGION]
```

`REGION` defaults to `north`. The output, with SQLite:

```
Everyone
        name   region     balance
         Ann    north     1200.50
          Bo    north      850.00
          Cy    south      400.00
         Mia    south         n/a
        Zoë     west     2100.00

People in south
          Cy      400.00
  total: 400.00 over 1 person(s)

After a 10% raise in south

People in south
          Cy      440.00
  total: 440.00 over 1 person(s)

Rows: 5, inside the transaction: 6
After the rollback: 5

A bad statement: SQLSTATE HY000
  [HY000] [SQLite]near "nothing": syntax error (1)
```

## Sources

| File | Contents |
|---|---|
| `src/odbcdemo.pas` | the program: the schema, seed rows, queries, the update, the rollback and the error |
| `../../rtl/odbc.pas` | the RTL's `odbc` unit: the ODBC 3.x routines (the `W` ones), constants, structs and string helpers |
| `src/lib/odbcdb.pas` | `TOdbcDb` (connection and statement), `EOdbcError`, and `OdbcDriverList` / `OdbcSourceList` |

## What it shows

- **C integration through a driver manager.** The calls go to unixODBC (Linux,
  macOS) or `odbc32.dll` (Windows); the driver, not p3, speaks to the
  database. The same program runs against SQLite, PostgreSQL, MySQL or SQL
  Server: only the connection string changes.
- **UTF-16 text.** ODBC's `W` functions take `SQLWCHAR`, 16 bits on all three
  systems. `OdbcToWide` and `OdbcFromWide` convert from and to `string`
  (UTF-8), and `OdbcGetString` reads a value of any length: the name `Zoë`
  goes in and comes back as it was.
- **Bound parameters.** `Prepare` takes `?` marks; `BindInt`, `BindReal`,
  `BindText` and `BindNull` fill a slot; `Execute` sends them. ODBC keeps
  pointers to what is bound, so the values live in the object, and
  `unsafe` blocks mark where the unit takes their addresses. The 64-bit
  indicators (`SQLLEN`) carry the length or `SQL_NULL_DATA`.
- **NULL.** A column is read once per row; `WasNull` tells whether the last
  `Get*` found NULL (Mia has no balance).
- **Transactions.** `BeginTrans` turns autocommit off; `Commit` and `Rollback`
  end the transaction and turn it back on.
- **Errors.** A failing call becomes `EOdbcError`, whose `State` is the SQLSTATE
  (`IM002` for a data source that does not exist) and whose message is the
  driver's, from `OdbcDiag`.

## Requirements and limits

A driver manager and a driver. Debian and Ubuntu: `unixodbc-dev` to link, and
a driver such as `libsqliteodbc` or `odbc-postgresql`. macOS: `brew install
unixodbc` (the project's `libraryPaths` names Homebrew's folder) and a driver
registered with it. Windows: nothing for the manager; the driver is the one
installed with the database.

The wrapper is meant to be readable: one statement at a time, at most eight
parameters, results read as text, integers or doubles, and no blobs, dates,
catalog calls or asynchronous execution (a call blocks the thread). The
SQL it runs (`INTEGER`, `VARCHAR`, `DOUBLE PRECISION`, `DROP TABLE`) is plain
enough for the common databases, but the table is created and dropped in
whatever database you point it at, so use a scratch one.
