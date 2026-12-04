{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit odbc;

{$H+}

{ ODBC 3.x, imported from the API's specification (the Microsoft ODBC
  Programmer's Reference, learn.microsoft.com/sql/odbc, and the numbers of
  the unixODBC headers sql.h, sqlext.h and sqltypes.h checked against it):
  the routines of the driver manager that every system carries, as `cdecl;
  external 'odbc'` declarations. The linker names the library odbc: -lodbc
  with unixODBC (Linux, and macOS from Homebrew: add -L/opt/homebrew/lib, or
  "libraryDirs" in p3.json), and odbc32 on Windows (the driver maps it).
  There is no ODBC to link on a system without a driver manager.

  Text. Every routine that takes text is the W one (SQLConnectW,
  SQLExecDirectW, SQLGetDiagRecW, ...), whose SQLWCHAR is a 16-bit UTF-16 unit
  (a `word`), on Windows and with unixODBC alike. The narrow routines are not
  declared: on Windows they speak the ANSI code page, not UTF-8. iODBC, whose
  SQLWCHAR is 4 bytes, is not supported. OdbcToWide and OdbcFromWide convert
  between a string (UTF-8) and a zero-terminated array of SQLWCHAR, and the
  Odbc* routines at the end of the interface take and give strings.

  Sizes. SQLRETURN and SQLSMALLINT are 16 bits, SQLINTEGER 32, and SQLLEN and
  SQLULEN (the length and indicator arguments of SQLBindCol, SQLGetData and
  SQLBindParameter, and what SQLRowCount, SQLDescribeCol's column size and
  SQLBindParameter's column size and buffer length use) are pointer-sized:
  64 bits here. An indicator is a variable of type SQLLEN: SQL_NULL_DATA (-1)
  for NULL, else the byte length of the data.

  Handles. SQLAllocHandle makes an environment (SQL_HANDLE_ENV, nil
  parent), connections of it (SQL_HANDLE_DBC) and statements of a connection
  (SQL_HANDLE_STMT); SQLFreeHandle gives them back, a statement and a
  connection before their parent. SQLSetEnvAttrInt(Env, SQL_ATTR_ODBC_VERSION,
  SQL_OV_ODBC3, 0) comes first.
  The null of each handle is nil. A return code of SQL_SUCCEEDED means the
  call worked (SQL_SUCCESS or SQL_SUCCESS_WITH_INFO); the reason for any
  other, and the warnings of SQL_SUCCESS_WITH_INFO, are in the diagnostic
  records of the handle (SQLGetDiagRecW, or OdbcDiag below): a five-letter
  SQLSTATE, a native error and a message.

  Buffers. Every output buffer is a pointer and a length: lengths of W
  routines count SQLWCHAR units, except SQLGetData, SQLBindCol,
  SQLBindParameter and SQLGetInfoW's InfoValue, which count bytes. A buffer
  for SQL_C_WCHAR text has room for the terminating zero unit. Pointers are
  passed as @Buffer[0] in an `unsafe` block, or for scalars @Variable.

  Calls block the calling thread until the driver answers; do not call from
  a task that must stay responsive.

  Not imported: the narrow and ANSI routines, SQLBrowseConnect, the
  asynchronous completion routines, SQLCompleteAsync, the connection pooling
  functions of the driver, the installer API (odbcinst), the interval and
  big numeric structures, and the obsolete 2.x routines (SQLAllocEnv,
  SQLError, SQLColAttributes, ...). }

interface

type
  SQLSMALLINT = smallint;
  PSQLSMALLINT = ^SQLSMALLINT;
  SQLUSMALLINT = word;
  PSQLUSMALLINT = ^SQLUSMALLINT;
  SQLINTEGER = longint;
  PSQLINTEGER = ^SQLINTEGER;
  SQLUINTEGER = cardinal;
  SQLLEN = int64;
  PSQLLEN = ^SQLLEN;
  SQLULEN = qword;
  PSQLULEN = ^SQLULEN;
  SQLRETURN = smallint;
  SQLWCHAR = word;                  { a UTF-16 unit }
  PSQLWCHAR = ^SQLWCHAR;
  TOdbcWide = array of SQLWCHAR;    { UTF-16, with the terminating zero }

  SQLHANDLE = pointer;
  SQLHENV = pointer;                { an environment }
  SQLHDBC = pointer;                { a connection }
  SQLHSTMT = pointer;               { a statement }
  SQLHDESC = pointer;               { a descriptor }
  SQLPOINTER = pointer;

  { SQL_C_TYPE_DATE, SQL_C_TYPE_TIME and SQL_C_TYPE_TIMESTAMP values. }
  TSQLDateStruct = record
    Year: smallint;
    Month, Day: word;
  end;
  TSQLTimeStruct = record
    Hour, Minute, Second: word;
  end;
  TSQLTimestampStruct = record
    Year: smallint;
    Month, Day, Hour, Minute, Second: word;
    Fraction: cardinal;             { nanoseconds }
  end;
  { SQL_C_NUMERIC: Val is the little-endian integer; Sign 1 is positive. }
  TSQLNumericStruct = record
    Precision: byte;
    Scale: shortint;
    Sign: byte;
    Val: array[0..15] of byte;
  end;
  { SQL_C_GUID is a TGUID (the predeclared record, 16 bytes). }

const
  { Return codes }
  SQL_SUCCESS = 0;
  SQL_SUCCESS_WITH_INFO = 1;
  SQL_NO_DATA = 100;
  SQL_ERROR = -1;
  SQL_INVALID_HANDLE = -2;
  SQL_STILL_EXECUTING = 2;
  SQL_NEED_DATA = 99;
  SQL_PARAM_DATA_AVAILABLE = 101;

  { Handle types (the null handle is nil) }
  SQL_HANDLE_ENV = 1;
  SQL_HANDLE_DBC = 2;
  SQL_HANDLE_STMT = 3;
  SQL_HANDLE_DESC = 4;

  { Lengths and indicators }
  SQL_NULL_DATA = -1;
  SQL_DATA_AT_EXEC = -2;
  SQL_NTS = -3;
  SQL_NO_TOTAL = -4;
  SQL_DEFAULT_PARAM = -5;
  SQL_SQLSTATE_SIZE = 5;
  SQL_MAX_MESSAGE_LENGTH = 512;
  SQL_MAX_DSN_LENGTH = 32;
  SQL_MAX_OPTION_STRING_LENGTH = 256;

  { Environment attributes }
  SQL_ATTR_ODBC_VERSION = 200;
  SQL_ATTR_CONNECTION_POOLING = 201;
  SQL_ATTR_CP_MATCH = 202;
  SQL_ATTR_OUTPUT_NTS = 10001;
  SQL_OV_ODBC2 = 2;
  SQL_OV_ODBC3 = 3;
  SQL_OV_ODBC3_80 = 380;
  SQL_CP_OFF = 0;
  SQL_CP_ONE_PER_DRIVER = 1;
  SQL_CP_ONE_PER_HENV = 2;

  { Connection attributes }
  SQL_ATTR_ACCESS_MODE = 101;
  SQL_ATTR_AUTOCOMMIT = 102;
  SQL_ATTR_LOGIN_TIMEOUT = 103;
  SQL_ATTR_CONNECTION_TIMEOUT = 113;
  SQL_ATTR_TXN_ISOLATION = 108;
  SQL_ATTR_CURRENT_CATALOG = 109;
  SQL_ATTR_PACKET_SIZE = 112;
  SQL_ATTR_CONNECTION_DEAD = 1209;
  SQL_MODE_READ_WRITE = 0;
  SQL_MODE_READ_ONLY = 1;
  SQL_AUTOCOMMIT_OFF = 0;
  SQL_AUTOCOMMIT_ON = 1;
  SQL_TXN_READ_UNCOMMITTED = 1;
  SQL_TXN_READ_COMMITTED = 2;
  SQL_TXN_REPEATABLE_READ = 4;
  SQL_TXN_SERIALIZABLE = 8;
  SQL_CD_TRUE = 1;
  SQL_CD_FALSE = 0;

  { Statement attributes }
  SQL_ATTR_QUERY_TIMEOUT = 0;
  SQL_ATTR_MAX_ROWS = 1;
  SQL_ATTR_MAX_LENGTH = 3;
  SQL_ATTR_NOSCAN = 2;
  SQL_ATTR_CURSOR_TYPE = 6;
  SQL_ATTR_CONCURRENCY = 7;
  SQL_ATTR_CURSOR_SCROLLABLE = -1;
  SQL_ATTR_CURSOR_SENSITIVITY = -2;
  SQL_ATTR_ROW_ARRAY_SIZE = 27;
  SQL_ATTR_ROW_STATUS_PTR = 25;
  SQL_ATTR_ROWS_FETCHED_PTR = 26;
  SQL_ATTR_ROW_BIND_TYPE = 5;
  SQL_ATTR_PARAMSET_SIZE = 22;
  SQL_ATTR_ASYNC_ENABLE = 4;
  SQL_ATTR_RETRIEVE_DATA = 11;
  SQL_CURSOR_FORWARD_ONLY = 0;
  SQL_CURSOR_KEYSET_DRIVEN = 1;
  SQL_CURSOR_DYNAMIC = 2;
  SQL_CURSOR_STATIC = 3;
  SQL_CONCUR_READ_ONLY = 1;
  SQL_CONCUR_LOCK = 2;
  SQL_CONCUR_ROWVER = 3;
  SQL_CONCUR_VALUES = 4;
  SQL_BIND_BY_COLUMN = 0;
  SQL_NONSCROLLABLE = 0;
  SQL_SCROLLABLE = 1;

  { SQL data types }
  SQL_UNKNOWN_TYPE = 0;
  SQL_CHAR = 1;
  SQL_NUMERIC = 2;
  SQL_DECIMAL = 3;
  SQL_INTEGER = 4;
  SQL_SMALLINT = 5;
  SQL_FLOAT = 6;
  SQL_REAL = 7;
  SQL_DOUBLE = 8;
  SQL_DATETIME = 9;
  SQL_VARCHAR = 12;
  SQL_TYPE_DATE = 91;
  SQL_TYPE_TIME = 92;
  SQL_TYPE_TIMESTAMP = 93;
  SQL_LONGVARCHAR = -1;
  SQL_BINARY = -2;
  SQL_VARBINARY = -3;
  SQL_LONGVARBINARY = -4;
  SQL_BIGINT = -5;
  SQL_TINYINT = -6;
  SQL_BIT = -7;
  SQL_WCHAR = -8;
  SQL_WVARCHAR = -9;
  SQL_WLONGVARCHAR = -10;
  SQL_GUID = -11;
  SQL_ALL_TYPES = 0;

  { C data types (the ValueType of SQLBindCol, SQLGetData, SQLBindParameter) }
  SQL_C_CHAR = 1;
  SQL_C_WCHAR = -8;
  SQL_C_LONG = 4;
  SQL_C_SHORT = 5;
  SQL_C_FLOAT = 7;
  SQL_C_DOUBLE = 8;
  SQL_C_NUMERIC = 2;
  SQL_C_DEFAULT = 99;
  SQL_C_BIT = -7;
  SQL_C_TINYINT = -6;
  SQL_C_SLONG = -16;
  SQL_C_SSHORT = -15;
  SQL_C_STINYINT = -26;
  SQL_C_ULONG = -18;
  SQL_C_USHORT = -17;
  SQL_C_UTINYINT = -28;
  SQL_C_SBIGINT = -25;
  SQL_C_UBIGINT = -27;
  SQL_C_BINARY = -2;
  SQL_C_BOOKMARK = -27;
  SQL_C_GUID = -11;
  SQL_C_TYPE_DATE = 91;
  SQL_C_TYPE_TIME = 92;
  SQL_C_TYPE_TIMESTAMP = 93;

  { Nullability, searchability }
  SQL_NO_NULLS = 0;
  SQL_NULLABLE = 1;
  SQL_NULLABLE_UNKNOWN = 2;

  { SQLFreeStmt, SQLEndTran, SQLFetchScroll }
  SQL_CLOSE = 0;
  SQL_DROP = 1;
  SQL_UNBIND = 2;
  SQL_RESET_PARAMS = 3;
  SQL_COMMIT = 0;
  SQL_ROLLBACK = 1;
  SQL_FETCH_NEXT = 1;
  SQL_FETCH_FIRST = 2;
  SQL_FETCH_LAST = 3;
  SQL_FETCH_PRIOR = 4;
  SQL_FETCH_ABSOLUTE = 5;
  SQL_FETCH_RELATIVE = 6;

  { SQLBindParameter's InputOutputType }
  SQL_PARAM_TYPE_UNKNOWN = 0;
  SQL_PARAM_INPUT = 1;
  SQL_PARAM_INPUT_OUTPUT = 2;
  SQL_RESULT_COL = 3;
  SQL_PARAM_OUTPUT = 4;
  SQL_RETURN_VALUE = 5;

  { SQLDriverConnect's DriverCompletion }
  SQL_DRIVER_NOPROMPT = 0;
  SQL_DRIVER_COMPLETE = 1;
  SQL_DRIVER_PROMPT = 2;
  SQL_DRIVER_COMPLETE_REQUIRED = 3;

  { SQLDataSources, SQLDrivers directions }

  { Diagnostic fields }
  SQL_DIAG_RETURNCODE = 1;
  SQL_DIAG_NUMBER = 2;
  SQL_DIAG_ROW_COUNT = 3;
  SQL_DIAG_SQLSTATE = 4;
  SQL_DIAG_NATIVE = 5;
  SQL_DIAG_MESSAGE_TEXT = 6;
  SQL_DIAG_DYNAMIC_FUNCTION = 7;
  SQL_DIAG_CLASS_ORIGIN = 8;
  SQL_DIAG_SUBCLASS_ORIGIN = 9;
  SQL_DIAG_CONNECTION_NAME = 10;
  SQL_DIAG_SERVER_NAME = 11;

  { SQLGetInfo }
  SQL_DATA_SOURCE_NAME = 2;
  SQL_DRIVER_NAME = 6;
  SQL_DRIVER_VER = 7;
  SQL_DRIVER_ODBC_VER = 77;
  SQL_ODBC_VER = 10;
  SQL_SERVER_NAME = 13;
  SQL_DATABASE_NAME = 16;
  SQL_DBMS_NAME = 17;
  SQL_DBMS_VER = 18;
  SQL_USER_NAME = 47;
  SQL_IDENTIFIER_QUOTE_CHAR = 29;
  SQL_CATALOG_NAME_SEPARATOR = 41;
  SQL_MAX_COLUMN_NAME_LEN = 30;
  SQL_MAX_TABLE_NAME_LEN = 35;
  SQL_TXN_CAPABLE = 46;
  SQL_DEFAULT_TXN_ISOLATION = 26;
  SQL_GETDATA_EXTENSIONS = 81;
  SQL_CURSOR_COMMIT_BEHAVIOR = 23;
  SQL_ACTIVE_STATEMENTS = 1;
  SQL_MAX_CONCURRENT_ACTIVITIES = 1;
  SQL_SEARCH_PATTERN_ESCAPE = 14;
  SQL_KEYWORDS = 89;

  { SQLColAttribute (field identifiers) }
  SQL_DESC_COUNT = 1001;
  SQL_DESC_TYPE = 1002;
  SQL_DESC_LENGTH = 1003;
  SQL_DESC_PRECISION = 1005;
  SQL_DESC_SCALE = 1006;
  SQL_DESC_NULLABLE = 1008;
  SQL_DESC_NAME = 1011;
  SQL_DESC_UNNAMED = 1012;
  SQL_DESC_CONCISE_TYPE = 2;
  SQL_DESC_DISPLAY_SIZE = 6;
  SQL_DESC_AUTO_UNIQUE_VALUE = 11;
  SQL_DESC_BASE_COLUMN_NAME = 22;
  SQL_DESC_BASE_TABLE_NAME = 23;
  SQL_DESC_CASE_SENSITIVE = 12;
  SQL_DESC_LABEL = 18;
  SQL_DESC_OCTET_LENGTH = 1013;
  SQL_DESC_SCHEMA_NAME = 16;
  SQL_DESC_CATALOG_NAME = 17;
  SQL_DESC_TABLE_NAME = 15;
  SQL_DESC_TYPE_NAME = 14;
  SQL_DESC_UNSIGNED = 8;
  SQL_DESC_UPDATABLE = 10;

  { SQLSpecialColumns, SQLStatistics }
  SQL_BEST_ROWID = 1;
  SQL_ROWVER = 2;
  SQL_SCOPE_CURROW = 0;
  SQL_SCOPE_TRANSACTION = 1;
  SQL_SCOPE_SESSION = 2;
  SQL_INDEX_UNIQUE = 0;
  SQL_INDEX_ALL = 1;
  SQL_QUICK = 0;
  SQL_ENSURE = 1;

  { SQLSetPos and SQLBulkOperations }
  SQL_POSITION = 0;
  SQL_REFRESH = 1;
  SQL_UPDATE = 2;
  SQL_DELETE = 3;
  SQL_ADD = 4;
  SQL_LOCK_NO_CHANGE = 0;
  SQL_LOCK_EXCLUSIVE = 1;
  SQL_LOCK_UNLOCK = 2;

{ The result of a call worked: SQL_SUCCESS or SQL_SUCCESS_WITH_INFO. }
function SQL_SUCCEEDED(rc: SQLRETURN): boolean;

{ --- Handles, environment, connections --- }

function SQLAllocHandle(HandleType: SQLSMALLINT; InputHandle: SQLHANDLE;
  var OutputHandle: SQLHANDLE): SQLRETURN; cdecl; external 'odbc';
function SQLFreeHandle(HandleType: SQLSMALLINT; Handle: SQLHANDLE): SQLRETURN;
  cdecl; external 'odbc';
function SQLSetEnvAttr(Env: SQLHENV; Attribute: SQLINTEGER; Value: pointer;
  StringLength: SQLINTEGER): SQLRETURN; cdecl; external 'odbc';
{ The attributes with a number for a value (SQL_ATTR_ODBC_VERSION,
  SQL_ATTR_AUTOCOMMIT, SQL_ATTR_LOGIN_TIMEOUT, SQL_ATTR_QUERY_TIMEOUT, ...)
  are passed in the pointer parameter in C: the ...Int routines are the same
  functions with the number in an integer of that size (StringLength 0). }
function SQLSetEnvAttrInt(Env: SQLHENV; Attribute: SQLINTEGER; Value: PtrInt;
  StringLength: SQLINTEGER): SQLRETURN; cdecl; external 'odbc' name 'SQLSetEnvAttr';
function SQLGetEnvAttr(Env: SQLHENV; Attribute: SQLINTEGER; Value: pointer;
  BufferLength: SQLINTEGER; StringLength: PSQLINTEGER): SQLRETURN;
  cdecl; external 'odbc';
function SQLConnectW(Dbc: SQLHDBC; ServerName: PSQLWCHAR;
  NameLength1: SQLSMALLINT; UserName: PSQLWCHAR; NameLength2: SQLSMALLINT;
  Authentication: PSQLWCHAR; NameLength3: SQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLDriverConnectW(Dbc: SQLHDBC; WindowHandle: pointer;
  InConnectionString: PSQLWCHAR; StringLength1: SQLSMALLINT;
  OutConnectionString: PSQLWCHAR; BufferLength: SQLSMALLINT;
  StringLength2: PSQLSMALLINT; DriverCompletion: SQLUSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLDisconnect(Dbc: SQLHDBC): SQLRETURN; cdecl; external 'odbc';
function SQLSetConnectAttrW(Dbc: SQLHDBC; Attribute: SQLINTEGER;
  Value: pointer; StringLength: SQLINTEGER): SQLRETURN; cdecl; external 'odbc';
function SQLSetConnectAttrIntW(Dbc: SQLHDBC; Attribute: SQLINTEGER;
  Value: PtrInt; StringLength: SQLINTEGER): SQLRETURN;
  cdecl; external 'odbc' name 'SQLSetConnectAttrW';
function SQLGetConnectAttrW(Dbc: SQLHDBC; Attribute: SQLINTEGER;
  Value: pointer; BufferLength: SQLINTEGER; StringLength: PSQLINTEGER): SQLRETURN;
  cdecl; external 'odbc';
function SQLGetInfoW(Dbc: SQLHDBC; InfoType: SQLUSMALLINT; InfoValue: pointer;
  BufferLength: SQLSMALLINT; StringLength: PSQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLGetFunctions(Dbc: SQLHDBC; FunctionId: SQLUSMALLINT;
  Supported: PSQLUSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLEndTran(HandleType: SQLSMALLINT; Handle: SQLHANDLE;
  CompletionType: SQLSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLNativeSqlW(Dbc: SQLHDBC; InStatementText: PSQLWCHAR;
  TextLength1: SQLINTEGER; OutStatementText: PSQLWCHAR; BufferLength: SQLINTEGER;
  TextLength2: PSQLINTEGER): SQLRETURN; cdecl; external 'odbc';

{ The data sources and drivers the driver manager knows (Direction is
  SQL_FETCH_NEXT, SQL_FETCH_FIRST); SQL_NO_DATA ends the list. Lengths count
  SQLWCHAR units. }
function SQLDataSourcesW(Env: SQLHENV; Direction: SQLUSMALLINT;
  ServerName: PSQLWCHAR; BufferLength1: SQLSMALLINT; NameLength1: PSQLSMALLINT;
  Description: PSQLWCHAR; BufferLength2: SQLSMALLINT; NameLength2: PSQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLDriversW(Env: SQLHENV; Direction: SQLUSMALLINT;
  DriverDescription: PSQLWCHAR; BufferLength1: SQLSMALLINT;
  DescriptionLength: PSQLSMALLINT; DriverAttributes: PSQLWCHAR;
  BufferLength2: SQLSMALLINT; AttributesLength: PSQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';

{ --- Statements: prepare, bind, execute --- }

function SQLSetStmtAttrW(Stmt: SQLHSTMT; Attribute: SQLINTEGER; Value: pointer;
  StringLength: SQLINTEGER): SQLRETURN; cdecl; external 'odbc';
function SQLSetStmtAttrIntW(Stmt: SQLHSTMT; Attribute: SQLINTEGER;
  Value: PtrInt; StringLength: SQLINTEGER): SQLRETURN;
  cdecl; external 'odbc' name 'SQLSetStmtAttrW';
function SQLGetStmtAttrW(Stmt: SQLHSTMT; Attribute: SQLINTEGER; Value: pointer;
  BufferLength: SQLINTEGER; StringLength: PSQLINTEGER): SQLRETURN;
  cdecl; external 'odbc';
function SQLPrepareW(Stmt: SQLHSTMT; StatementText: PSQLWCHAR;
  TextLength: SQLINTEGER): SQLRETURN; cdecl; external 'odbc';
function SQLExecDirectW(Stmt: SQLHSTMT; StatementText: PSQLWCHAR;
  TextLength: SQLINTEGER): SQLRETURN; cdecl; external 'odbc';
function SQLExecute(Stmt: SQLHSTMT): SQLRETURN; cdecl; external 'odbc';
function SQLNumParams(Stmt: SQLHSTMT; ParameterCount: PSQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLDescribeParam(Stmt: SQLHSTMT; ParameterNumber: SQLUSMALLINT;
  DataType: PSQLSMALLINT; ParameterSize: PSQLULEN; DecimalDigits: PSQLSMALLINT;
  Nullable: PSQLSMALLINT): SQLRETURN; cdecl; external 'odbc';
{ ValueType is the C type of the program's buffer (SQL_C_*), ParameterType
  the SQL type of the parameter (SQL_*); StrLen_or_IndPtr points to an SQLLEN
  holding SQL_NULL_DATA, SQL_NTS, the byte length or SQL_DATA_AT_EXEC; the
  buffer and the indicator have to stay valid until the statement has run. }
function SQLBindParameter(Stmt: SQLHSTMT; ParameterNumber: SQLUSMALLINT;
  InputOutputType: SQLSMALLINT; ValueType: SQLSMALLINT;
  ParameterType: SQLSMALLINT; ColumnSize: SQLULEN; DecimalDigits: SQLSMALLINT;
  ParameterValue: pointer; BufferLength: SQLLEN; StrLen_or_Ind: PSQLLEN): SQLRETURN;
  cdecl; external 'odbc';
function SQLParamData(Stmt: SQLHSTMT; var Value: pointer): SQLRETURN;
  cdecl; external 'odbc';
function SQLPutData(Stmt: SQLHSTMT; Data: pointer; StrLen_or_Ind: SQLLEN): SQLRETURN;
  cdecl; external 'odbc';
function SQLCancel(Stmt: SQLHSTMT): SQLRETURN; cdecl; external 'odbc';
function SQLCancelHandle(HandleType: SQLSMALLINT; Handle: SQLHANDLE): SQLRETURN;
  cdecl; external 'odbc';
function SQLCloseCursor(Stmt: SQLHSTMT): SQLRETURN; cdecl; external 'odbc';
{ Option: SQL_CLOSE, SQL_UNBIND or SQL_RESET_PARAMS (SQL_DROP is
  SQLFreeHandle's work now). }
function SQLFreeStmt(Stmt: SQLHSTMT; Option: SQLUSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLGetCursorNameW(Stmt: SQLHSTMT; CursorName: PSQLWCHAR;
  BufferLength: SQLSMALLINT; NameLength: PSQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLSetCursorNameW(Stmt: SQLHSTMT; CursorName: PSQLWCHAR;
  NameLength: SQLSMALLINT): SQLRETURN; cdecl; external 'odbc';

{ --- Results: columns, fetch --- }

function SQLNumResultCols(Stmt: SQLHSTMT; ColumnCount: PSQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLDescribeColW(Stmt: SQLHSTMT; ColumnNumber: SQLUSMALLINT;
  ColumnName: PSQLWCHAR; BufferLength: SQLSMALLINT; NameLength: PSQLSMALLINT;
  DataType: PSQLSMALLINT; ColumnSize: PSQLULEN; DecimalDigits: PSQLSMALLINT;
  Nullable: PSQLSMALLINT): SQLRETURN; cdecl; external 'odbc';
{ CharacterAttribute takes a text buffer (BufferLength in bytes) or, for a
  numeric field, nothing: NumericAttribute gets the number. }
function SQLColAttributeW(Stmt: SQLHSTMT; ColumnNumber: SQLUSMALLINT;
  FieldIdentifier: SQLUSMALLINT; CharacterAttribute: pointer;
  BufferLength: SQLSMALLINT; StringLength: PSQLSMALLINT;
  NumericAttribute: PSQLLEN): SQLRETURN; cdecl; external 'odbc';
{ Binds column ColumnNumber of every row fetched to TargetValue (a buffer
  of BufferLength bytes) and StrLen_or_Ind; they stay bound until SQLFreeStmt
  with SQL_UNBIND. }
function SQLBindCol(Stmt: SQLHSTMT; ColumnNumber: SQLUSMALLINT;
  TargetType: SQLSMALLINT; TargetValue: pointer; BufferLength: SQLLEN;
  StrLen_or_Ind: PSQLLEN): SQLRETURN; cdecl; external 'odbc';
function SQLFetch(Stmt: SQLHSTMT): SQLRETURN; cdecl; external 'odbc';
function SQLFetchScroll(Stmt: SQLHSTMT; FetchOrientation: SQLSMALLINT;
  FetchOffset: SQLLEN): SQLRETURN; cdecl; external 'odbc';
{ One column of the current row; SQL_SUCCESS_WITH_INFO and SQLSTATE 01004 mean
  the text did not fit: the rest comes with the next call (SQL_NO_DATA after
  the last). The indicator is the length that was left, SQL_NO_TOTAL, or
  SQL_NULL_DATA. }
function SQLGetData(Stmt: SQLHSTMT; ColumnNumber: SQLUSMALLINT;
  TargetType: SQLSMALLINT; TargetValue: pointer; BufferLength: SQLLEN;
  StrLen_or_Ind: PSQLLEN): SQLRETURN; cdecl; external 'odbc';
function SQLSetPos(Stmt: SQLHSTMT; RowNumber: SQLULEN; Operation: SQLUSMALLINT;
  LockType: SQLUSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLBulkOperations(Stmt: SQLHSTMT; Operation: SQLUSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLRowCount(Stmt: SQLHSTMT; RowCount: PSQLLEN): SQLRETURN;
  cdecl; external 'odbc';
function SQLMoreResults(Stmt: SQLHSTMT): SQLRETURN; cdecl; external 'odbc';

{ --- Diagnostics --- }

{ Record RecNumber (from 1) of Handle's diagnostics: the five characters of
  SQLSTATE (and a zero unit: the buffer has 6 units), the native error and
  the message (BufferLength units; TextLength is the full length).
  SQL_NO_DATA after the last record. }
function SQLGetDiagRecW(HandleType: SQLSMALLINT; Handle: SQLHANDLE;
  RecNumber: SQLSMALLINT; SQLState: PSQLWCHAR; NativeError: PSQLINTEGER;
  MessageText: PSQLWCHAR; BufferLength: SQLSMALLINT; TextLength: PSQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLGetDiagFieldW(HandleType: SQLSMALLINT; Handle: SQLHANDLE;
  RecNumber: SQLSMALLINT; DiagIdentifier: SQLSMALLINT; DiagInfo: pointer;
  BufferLength: SQLSMALLINT; StringLength: PSQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';

{ --- The catalog: result sets of the tables, columns and keys. A name is a
      pointer and a length (SQL_NTS for zero-terminated), nil for "any". --- }

function SQLTablesW(Stmt: SQLHSTMT; Catalog: PSQLWCHAR; NameLength1: SQLSMALLINT;
  Schema: PSQLWCHAR; NameLength2: SQLSMALLINT; TableName: PSQLWCHAR;
  NameLength3: SQLSMALLINT; TableType: PSQLWCHAR; NameLength4: SQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLColumnsW(Stmt: SQLHSTMT; Catalog: PSQLWCHAR; NameLength1: SQLSMALLINT;
  Schema: PSQLWCHAR; NameLength2: SQLSMALLINT; TableName: PSQLWCHAR;
  NameLength3: SQLSMALLINT; ColumnName: PSQLWCHAR; NameLength4: SQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLPrimaryKeysW(Stmt: SQLHSTMT; Catalog: PSQLWCHAR; NameLength1: SQLSMALLINT;
  Schema: PSQLWCHAR; NameLength2: SQLSMALLINT; TableName: PSQLWCHAR;
  NameLength3: SQLSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLForeignKeysW(Stmt: SQLHSTMT; PKCatalog: PSQLWCHAR;
  NameLength1: SQLSMALLINT; PKSchema: PSQLWCHAR; NameLength2: SQLSMALLINT;
  PKTable: PSQLWCHAR; NameLength3: SQLSMALLINT; FKCatalog: PSQLWCHAR;
  NameLength4: SQLSMALLINT; FKSchema: PSQLWCHAR; NameLength5: SQLSMALLINT;
  FKTable: PSQLWCHAR; NameLength6: SQLSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLStatisticsW(Stmt: SQLHSTMT; Catalog: PSQLWCHAR; NameLength1: SQLSMALLINT;
  Schema: PSQLWCHAR; NameLength2: SQLSMALLINT; TableName: PSQLWCHAR;
  NameLength3: SQLSMALLINT; Unique: SQLUSMALLINT; Reserved: SQLUSMALLINT): SQLRETURN;
  cdecl; external 'odbc';
function SQLSpecialColumnsW(Stmt: SQLHSTMT; IdentifierType: SQLUSMALLINT;
  Catalog: PSQLWCHAR; NameLength1: SQLSMALLINT; Schema: PSQLWCHAR;
  NameLength2: SQLSMALLINT; TableName: PSQLWCHAR; NameLength3: SQLSMALLINT;
  Scope: SQLUSMALLINT; Nullable: SQLUSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLProceduresW(Stmt: SQLHSTMT; Catalog: PSQLWCHAR; NameLength1: SQLSMALLINT;
  Schema: PSQLWCHAR; NameLength2: SQLSMALLINT; ProcName: PSQLWCHAR;
  NameLength3: SQLSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLProcedureColumnsW(Stmt: SQLHSTMT; Catalog: PSQLWCHAR;
  NameLength1: SQLSMALLINT; Schema: PSQLWCHAR; NameLength2: SQLSMALLINT;
  ProcName: PSQLWCHAR; NameLength3: SQLSMALLINT; ColumnName: PSQLWCHAR;
  NameLength4: SQLSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLTablePrivilegesW(Stmt: SQLHSTMT; Catalog: PSQLWCHAR;
  NameLength1: SQLSMALLINT; Schema: PSQLWCHAR; NameLength2: SQLSMALLINT;
  TableName: PSQLWCHAR; NameLength3: SQLSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLColumnPrivilegesW(Stmt: SQLHSTMT; Catalog: PSQLWCHAR;
  NameLength1: SQLSMALLINT; Schema: PSQLWCHAR; NameLength2: SQLSMALLINT;
  TableName: PSQLWCHAR; NameLength3: SQLSMALLINT; ColumnName: PSQLWCHAR;
  NameLength4: SQLSMALLINT): SQLRETURN; cdecl; external 'odbc';
function SQLGetTypeInfoW(Stmt: SQLHSTMT; DataType: SQLSMALLINT): SQLRETURN;
  cdecl; external 'odbc';

{ --- Descriptors --- }

function SQLCopyDesc(Source, Target: SQLHDESC): SQLRETURN; cdecl; external 'odbc';
function SQLGetDescFieldW(Desc: SQLHDESC; RecNumber: SQLSMALLINT;
  FieldIdentifier: SQLSMALLINT; Value: pointer; BufferLength: SQLINTEGER;
  StringLength: PSQLINTEGER): SQLRETURN; cdecl; external 'odbc';
function SQLSetDescFieldW(Desc: SQLHDESC; RecNumber: SQLSMALLINT;
  FieldIdentifier: SQLSMALLINT; Value: pointer; BufferLength: SQLINTEGER): SQLRETURN;
  cdecl; external 'odbc';

{ --- Strings: what the program needs to use the above with a string --- }

{ A string (UTF-8) as zero-terminated UTF-16; an invalid byte becomes U+FFFD. }
function OdbcToWide(const s: string): TOdbcWide;
{ The first Count units of W as a string (UTF-8); a lone surrogate becomes U+FFFD. }
function OdbcFromWide(const w: TOdbcWide; count: longint): string;

{ All the diagnostic records of Handle: '[SQLSTATE] message', one per line;
  '' if there are none. OdbcSqlState: the SQLSTATE of the first one. }
function OdbcDiag(HandleType: SQLSMALLINT; Handle: SQLHANDLE): string;
function OdbcSqlState(HandleType: SQLSMALLINT; Handle: SQLHANDLE): string;

{ SQLDriverConnectW (no prompt) with the connection string, and the completed
  one in OutStr. }
function OdbcDriverConnect(Dbc: SQLHDBC; const ConnStr: string;
  var OutStr: string): SQLRETURN;
{ SQLExecDirectW and SQLPrepareW with the statement text. }
function OdbcExecDirect(Stmt: SQLHSTMT; const Sql: string): SQLRETURN;
function OdbcPrepare(Stmt: SQLHSTMT; const Sql: string): SQLRETURN;
{ The name of column Col (from 1) of the result. }
function OdbcColumnName(Stmt: SQLHSTMT; Col: SQLUSMALLINT): string;
{ Column Col of the current row as a string, however long (read in pieces);
  IsNull is true, and Value empty, for NULL. The result is the return code
  of the last SQLGetData. }
function OdbcGetString(Stmt: SQLHSTMT; Col: SQLUSMALLINT; var Value: string;
  var IsNull: boolean): SQLRETURN;

implementation

function SQL_SUCCEEDED(rc: SQLRETURN): boolean;
begin
  SQL_SUCCEEDED := (rc and not 1) = 0;
end;

function OdbcToWide(const s: string): TOdbcWide;
var
  w: TOdbcWide;
  i, n, k, need, b: longint;
  cp: longint;
  c: longint;
begin
  SetLength(w, Length(s) + 1);
  n := Length(s);
  i := 1;
  k := 0;
  while i <= n do
  begin
    c := ord(s[i]);
    i := i + 1;
    if c < $80 then
      cp := c
    else
    begin
      if (c >= $C2) and (c <= $DF) then
      begin
        need := 1;
        cp := c and $1F;
      end
      else if (c >= $E0) and (c <= $EF) then
      begin
        need := 2;
        cp := c and $0F;
      end
      else if (c >= $F0) and (c <= $F4) then
      begin
        need := 3;
        cp := c and $07;
      end
      else
      begin
        need := 0;
        cp := $FFFD;
      end;
      while need > 0 do
      begin
        if i > n then
          b := -1
        else
          b := ord(s[i]);
        if (b < $80) or (b > $BF) then
        begin
          cp := $FFFD; { a continuation byte is missing: keep the next byte }
          need := 0;
        end
        else
        begin
          cp := (cp shl 6) or (b and $3F);
          i := i + 1;
          need := need - 1;
        end;
      end;
      if (cp > $10FFFF) or ((cp >= $D800) and (cp <= $DFFF)) or (cp < $80) or
         ((cp < $800) and (c >= $E0)) or ((cp < $10000) and (c >= $F0)) then
        cp := $FFFD; { out of range, a surrogate, or overlong }
    end;
    if cp >= $10000 then
    begin
      cp := cp - $10000;
      w[k] := $D800 or (cp shr 10);
      w[k + 1] := $DC00 or (cp and $3FF);
      k := k + 2;
    end
    else
    begin
      w[k] := cp;
      k := k + 1;
    end;
  end;
  w[k] := 0;
  SetLength(w, k + 1);
  OdbcToWide := w;
end;

function OdbcFromWide(const w: TOdbcWide; count: longint): string;
var
  s: string;
  i, k, u, u2, cp: longint;
begin
  if count > Length(w) then
    count := Length(w);
  SetLength(s, count * 3);
  i := 0;
  k := 0;
  while i < count do
  begin
    u := w[i];
    i := i + 1;
    cp := u;
    if (u >= $D800) and (u <= $DBFF) then
    begin
      if i < count then
        u2 := w[i]
      else
        u2 := 0;
      if (u2 >= $DC00) and (u2 <= $DFFF) then
      begin
        cp := $10000 + ((u - $D800) shl 10) + (u2 - $DC00);
        i := i + 1;
      end
      else
        cp := $FFFD;
    end
    else if (u >= $DC00) and (u <= $DFFF) then
      cp := $FFFD;
    if cp < $80 then
    begin
      s[k + 1] := chr(cp);
      k := k + 1;
    end
    else if cp < $800 then
    begin
      s[k + 1] := chr($C0 or (cp shr 6));
      s[k + 2] := chr($80 or (cp and $3F));
      k := k + 2;
    end
    else if cp < $10000 then
    begin
      s[k + 1] := chr($E0 or (cp shr 12));
      s[k + 2] := chr($80 or ((cp shr 6) and $3F));
      s[k + 3] := chr($80 or (cp and $3F));
      k := k + 3;
    end
    else
    begin
      s[k + 1] := chr($F0 or (cp shr 18));
      s[k + 2] := chr($80 or ((cp shr 12) and $3F));
      s[k + 3] := chr($80 or ((cp shr 6) and $3F));
      s[k + 4] := chr($80 or (cp and $3F));
      k := k + 4;
    end;
  end;
  SetLength(s, k);
  OdbcFromWide := s;
end;

{ One diagnostic record, from 1: false after the last. }
function diagRecord(HandleType: SQLSMALLINT; Handle: SQLHANDLE; rec: SQLSMALLINT;
  var state, msg: string): boolean;
var
  st: TOdbcWide;
  m: TOdbcWide;
  native: SQLINTEGER;
  len: SQLSMALLINT;
  rc: SQLRETURN;
begin
  SetLength(st, 6);
  SetLength(m, SQL_MAX_MESSAGE_LENGTH + 1);
  len := 0;
  unsafe
  rc := SQLGetDiagRecW(HandleType, Handle, rec, @st[0], @native, @m[0],
                       SQL_MAX_MESSAGE_LENGTH, @len);
  end;
  diagRecord := SQL_SUCCEEDED(rc);
  if not SQL_SUCCEEDED(rc) then
    exit;
  if len > SQL_MAX_MESSAGE_LENGTH then
    len := SQL_MAX_MESSAGE_LENGTH;
  state := OdbcFromWide(st, 5);
  msg := OdbcFromWide(m, len);
end;

function OdbcDiag(HandleType: SQLSMALLINT; Handle: SQLHANDLE): string;
var
  rec: SQLSMALLINT;
  state, msg, all: string;
begin
  all := '';
  rec := 1;
  while diagRecord(HandleType, Handle, rec, state, msg) do
  begin
    if rec > 1 then
      all := all + #10;
    all := all + '[' + state + '] ' + msg;
    rec := rec + 1;
  end;
  OdbcDiag := all;
end;

function OdbcSqlState(HandleType: SQLSMALLINT; Handle: SQLHANDLE): string;
var
  state, msg: string;
begin
  OdbcSqlState := '';
  if diagRecord(HandleType, Handle, 1, state, msg) then
    OdbcSqlState := state;
end;

function OdbcDriverConnect(Dbc: SQLHDBC; const ConnStr: string;
  var OutStr: string): SQLRETURN;
var
  inW, outW: TOdbcWide;
  len: SQLSMALLINT;
  rc: SQLRETURN;
begin
  inW := OdbcToWide(ConnStr);
  SetLength(outW, 1025);
  len := 0;
  unsafe
  rc := SQLDriverConnectW(Dbc, nil, @inW[0], SQL_NTS, @outW[0], 1024, @len,
                          SQL_DRIVER_NOPROMPT);
  end;
  OutStr := '';
  if SQL_SUCCEEDED(rc) then
  begin
    if len > 1024 then
      len := 1024;
    OutStr := OdbcFromWide(outW, len);
  end;
  OdbcDriverConnect := rc;
end;

function OdbcExecDirect(Stmt: SQLHSTMT; const Sql: string): SQLRETURN;
var
  w: TOdbcWide;
  rc: SQLRETURN;
begin
  w := OdbcToWide(Sql);
  unsafe
  rc := SQLExecDirectW(Stmt, @w[0], SQL_NTS);
  end;
  OdbcExecDirect := rc;
end;

function OdbcPrepare(Stmt: SQLHSTMT; const Sql: string): SQLRETURN;
var
  w: TOdbcWide;
  rc: SQLRETURN;
begin
  w := OdbcToWide(Sql);
  unsafe
  rc := SQLPrepareW(Stmt, @w[0], SQL_NTS);
  end;
  OdbcPrepare := rc;
end;

function OdbcColumnName(Stmt: SQLHSTMT; Col: SQLUSMALLINT): string;
var
  w: TOdbcWide;
  len: SQLSMALLINT;
  rc: SQLRETURN;
begin
  SetLength(w, 256);
  len := 0;
  unsafe
  rc := SQLDescribeColW(Stmt, Col, @w[0], 255, @len, nil, nil, nil, nil);
  end;
  OdbcColumnName := '';
  if SQL_SUCCEEDED(rc) then
  begin
    if len > 255 then
      len := 255;
    OdbcColumnName := OdbcFromWide(w, len);
  end;
end;

function OdbcGetString(Stmt: SQLHSTMT; Col: SQLUSMALLINT; var Value: string;
  var IsNull: boolean): SQLRETURN;
const
  Units = 1024; { per piece, with room for the terminating zero }
var
  buf, acc: TOdbcWide;
  ind: SQLLEN;
  rc: SQLRETURN;
  used, chunk, i: longint;
  more: boolean;
begin
  Value := '';
  IsNull := false;
  SetLength(buf, Units);
  SetLength(acc, 0);
  used := 0;
  repeat
    ind := 0;
    unsafe
    rc := SQLGetData(Stmt, Col, SQL_C_WCHAR, @buf[0], Units * 2, @ind);
    end;
    more := false;
    if (rc = SQL_NO_DATA) and (used > 0) then
      break; { the end of a long value that filled the last piece exactly }
    if not SQL_SUCCEEDED(rc) then
    begin
      OdbcGetString := rc;
      exit;
    end;
    if ind = SQL_NULL_DATA then
    begin
      IsNull := true;
      OdbcGetString := rc;
      exit;
    end;
    { the units of this piece: all that was left, or what the buffer holds
      without its terminator }
    if (ind = SQL_NO_TOTAL) or (ind >= (Units - 1) * 2) then
    begin
      chunk := Units - 1;
      more := true;
    end
    else
      chunk := ind div 2;
    SetLength(acc, used + chunk);
    for i := 0 to chunk - 1 do
      acc[used + i] := buf[i];
    used := used + chunk;
  until not more;
  Value := OdbcFromWide(acc, used);
  OdbcGetString := rc;
end;

end.
