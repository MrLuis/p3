program t_json;
{$H+}
{ pcjson test: the reader, and the writer's text (llvm::json's). }

uses pcsys, pcutil, pcjson;

procedure check(ok: boolean; const what: string);
begin
  if ok then
    sysWrite(sysOut, 'ok   ' + what + #10)
  else
    sysWrite(sysOut, 'FAIL ' + what + #10);
end;

{ parses text and writes it back }
function roundTrip(const text: string): string;
var
  v: PJVal;
  err: string;
  s: string;
begin
  s := text;
  if length(s) = 0 then
    exit('<empty>');
  if jParse(PCharArray(@s[1]), length(s), v, err) then
    roundTrip := jWrite(v)
  else
    roundTrip := 'error: ' + err;
end;

procedure expect(const text, want: string);
var
  got: string;
begin
  got := roundTrip(text);
  if got = want then
    sysWrite(sysOut, 'ok   ' + text + #10)
  else
    sysWrite(sysOut, 'FAIL ' + text + ': got ' + got + #10);
end;

var
  o, a: PJVal;
begin
  sysInit;
  { keys sorted, ", " and ": " }
  expect('{"b":[1,2,"x\n"],"a":null,"c":{"z":true}}',
         '{"a": null, "b": [1, 2, "x\n"], "c": {"z": true}}');
  expect(' [ ] ', '[]');
  expect('{}', '{}');
  expect('[-5, 0, 9223372036854775807, false]', '[-5, 0, 9223372036854775807, false]');
  expect('"é😀\/\\"', '"' + #$C3#$A9 + #$F0#$9F#$98#$80 + '/\\"');
  expect('"tab\there\u0001"', '"tab\there\u0001"');
  { the same key twice: the last wins }
  expect('{"k":1,"k":2}', '{"k": 2}');
  { errors }
  expect('{"a":1,}', 'error: expected a key in an object at byte 7');
  expect('[1 2]', 'error: expected , or ] in an array at byte 3');
  expect('{"a" 1}', 'error: expected : after a key at byte 5');
  expect('"abc', 'error: unterminated string at byte 4');
  expect('1 2', 'error: text after the value at byte 2');
  expect('nul', 'error: unexpected character at byte 0');
  expect('"\ud800"', 'error: lone surrogate at byte 7');
  { building and reading }
  o := jObj;
  jSet(o, 'method', jStr('initialize'));
  jSet(o, 'id', jInt(7));
  a := jArr;
  jAdd(a, jBool(true));
  jAdd(a, jNull);
  jSet(o, 'list', a);
  check(jWrite(o) = '{"id": 7, "list": [true, null], "method": "initialize"}', 'built object');
  check(jAsString(jGet(o, 'method'), '?') = 'initialize', 'jAsString');
  check(jAsInt(jGet(o, 'id'), 0) = 7, 'jAsInt');
  check(jAsString(jGet(o, 'id'), '?') = '?', 'jAsString of an int');
  check(jGet(o, 'none') = nil, 'a missing key');
  check(jCount(jGet(o, 'list')) = 2, 'jCount');
  sysFlush;
end.
