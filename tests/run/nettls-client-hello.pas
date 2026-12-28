// A ClientHello whose server_name extension says that its list is longer than it is:
// the server read past the message, and the runtime error ended the program. It is a
// decode_error (50) now, as in the other extensions.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t && %t | FileCheck %s
program nettlsclienthello;
{$H+}
uses sysutils, nettls;

var
  Cert, Key: string;
  Config: TTlsServerConfig;

function U16(N: Integer): string;
begin
  U16 := Chr(N shr 8) + Chr(N and 255);
end;

function Entry(Kind: Integer; const Name: string): string;
begin
  Entry := Chr(Kind) + U16(Length(Name)) + Name;
end;

{ a hello with one server_name extension, whose list is said to be ListLen bytes }
procedure Hello(const What: string; ListLen: Integer; const List: string);
var
  body, ext: string;
  engine: TTlsEngine;
begin
  ext := U16(0) + U16(2 + Length(List)) + U16(ListLen) + List;
  body := #3#3 + '0123456789abcdef0123456789abcdef' + #0 + U16(2) + #$13#$01 + #1#0 + U16(Length(ext)) + ext;
  body := #1#0 + U16(Length(body)) + body;
  engine := TTlsEngine.CreateServer(Config);
  engine.FeedCiphertextStr(#22#3#1 + U16(Length(body)) + body);
  WriteLn(What, ': ', engine.FailureAlert, ' ', engine.FailureReason);
  engine.Free;
end;

begin
  TlsMakeSelfSignedCert('a.b', ['a.b'], [], Cert, Key, tkEcP256, 30);
  Config := TTlsServerConfig.Create;
  Config.LoadPem(Cert, Key);
  Hello('list past the message', 65535, Entry(0, ''));
  // CHECK: list past the message: 50 nettls: ClientHello server_name length mismatch
  Hello('list too short', 3, Entry(0, 'a.b'));
  // CHECK-NEXT: list too short: 50 nettls: ClientHello server_name length mismatch
  Hello('entry past the list', 5, #0 + U16(900) + 'ab');
  // CHECK-NEXT: entry past the list: 50 nettls: server_name entry overflows
  Hello('half an entry', 8, Entry(0, 'a.b') + #0#0);
  // CHECK-NEXT: half an entry: 50 nettls: truncated server_name entry
  { a good list goes on to the next check: there is no supported_versions }
  Hello('good', 6, Entry(0, 'a.b'));
  // CHECK-NEXT: good: 70 nettls: client did not offer TLS 1.3
  Hello('two entries', 10, Entry(9, 'x') + Entry(0, 'a.b'));
  // CHECK-NEXT: two entries: 70 nettls: client did not offer TLS 1.3
  Config.Free;
end.
