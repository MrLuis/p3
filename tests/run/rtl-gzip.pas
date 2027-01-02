(* gzip: compress and decompress: each level, sizes about those of the window
   and of the blocks, what other programs wrote (stored, fixed and dynamic
   blocks, a header with everything in it, two members), and damaged input:
   each prefix, and each bit changed. Also that the compressed bytes stay the
   same from one version of the unit to the next: their checksum.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/rtl-gzip.expected
*)
{$H+}
program rtl_gzip;
uses sysutils, hashes, gzip;

procedure Bad(const What, S: string; Max: Integer = 1000000);
var
  n: Integer;
begin
  try
    n := Length(GzipDecompress(S, Max));
    Writeln(What, ': ', n, ' bytes');
  except
    on E: EGzipTooLarge do Writeln(What, ': (too large) ', E.Message);
    on E: EGzipError do Writeln(What, ': ', E.Message);
  end;
end;

procedure BadRaw(const What, Hex: string);
var
  z: string;
begin
  try
    HexDecode(Hex, z);
    z := Inflate(z);
    Writeln(What, ': "', z, '"');
  except
    on E: EGzipError do Writeln(What, ': ', E.Message);
  end;
end;

var
  Seed: Cardinal = 1;

function Next(N: Integer): Integer;
begin
  Seed := Seed xor (Seed shl 13);
  Seed := Seed xor (Seed shr 17);
  Seed := Seed xor (Seed shl 5);
  Result := Integer(Seed shr 1) mod N;
end;

{ Size bytes: of few kinds, or with copies of what came before }
function Some(Size, Kinds, Copies: Integer): string;
var
  i, n, d: Integer;
begin
  SetLength(Result, Size);
  i := 1;
  while i <= Size do
    if (i > 1) and (Next(100) < Copies) then
    begin
      d := 1 + Next(i - 1);
      if d > 40000 then
        d := 32760 + Next(10);
      n := 1 + Next(300);
      while (n > 0) and (i <= Size) do
      begin
        Result[i] := Result[i - d];
        i := i + 1;
        n := n - 1;
      end;
    end
    else
    begin
      Result[i] := Chr(Next(Kinds));
      i := i + 1;
    end;
end;

var
  Sum: Cardinal = 0;            { of all that was compressed }

procedure Round(const What, S: string);
var
  level: Integer;
  z, sizes: string;
  same: Boolean;
begin
  same := true;
  sizes := '';
  for level := 1 to 9 do
  begin
    z := GzipCompress(S, level);
    Sum := Crc32(IntToHex(Sum, 8) + z);
    same := same and (GzipDecompress(z, Length(S)) = S) and (Inflate(Deflate(S, level)) = S);
    if level in [1, 6, 9] then
      sizes := sizes + ' ' + IntToStr(Length(z));
  end;
  Writeln(What, ' ', Length(S), ' ->', sizes, ' ', same);
end;

const
  Sizes: array[0..11] of Integer = (0, 1, 2, 3, 4, 257, 258, 259, 32767, 32769, 65535, 65537);
var
  i, bit, wrong, fine, other: Integer;
  z, s: string;
begin
  for i := 0 to High(Sizes) do
    Round('one kind', Some(Sizes[i], 1, 0));
  Round('two kinds', Some(40000, 2, 0));
  Round('any', Some(70000, 256, 0));
  Round('copies', Some(200000, 256, 5));
  Round('more copies', Some(100000, 60, 50));
  Writeln('their bytes: ', IntToHex(Sum, 8));

  { by zlib 1.3.1, of 'hello hello hello hello' }
  BadRaw('stored', '010500faff68656c6c6f');
  BadRaw('fixed', 'cb48cdc9c957c8402701');
  BadRaw('dynamic', '4b4c4a4e494d4bcfc8cccacec9cdcb2f282c2a2e292d2bafa8ac524884832464900c010a2920a090' +
    '0a040a19a93939f9503291da06565556949795960000');
  { ends }
  Bad('nothing', '');
  Bad('text', 'this is no gzip');
  z := GzipCompress('abc');
  Bad('abc', z);
  Bad('twice', z + z);
  Bad('and more', z + 'x');
  Bad('two bytes', Copy(z, 1, 2));
  { FEXTRA, FNAME, FCOMMENT and FHCRC }
  Bad('a full header', #$1F#$8B#8#30#1#2#3#4#0#3#4#0 + 'abcd' + 'name'#0'comment'#0'xx' + Copy(z, 11, 99));
  Bad('a cut name', #$1F#$8B#8#8#1#2#3#4#0#3 + 'name');
  Bad('unknown flags', #$1F#$8B#8#$80 + Copy(z, 5, 99));
  Bad('method 7', #$1F#$8B#7 + Copy(z, 4, 99));
  z := GzipCompress(Some(1000, 1, 0));
  Bad('1000', z, 1000);
  Bad('1000 of 999', z, 999);
  Bad('twice, 1500', z + z, 1500);
  Bad('at most 0', GzipCompress(''), 0);
  BadRaw('block 3', '07');
  BadRaw('size', '010500000068656c6c6f');
  BadRaw('before the start', '4b04a200');
  BadRaw('and more', '4b040000');

  s := Some(3000, 40, 10);
  z := GzipCompress(s);
  fine := 0;
  for i := 0 to Length(z) - 1 do
    try
      GzipDecompress(Copy(z, 1, i));
      fine := fine + 1;
    except
      on E: EGzipError do ;
    end;
  Writeln('prefixes that are fine: ', fine);
  { (those of the header's time, system and level say nothing) }
  fine := 0;
  other := 0;
  for i := 1 to Length(z) do
    for bit := 0 to 7 do
    begin
      z[i] := Chr(Ord(z[i]) xor (1 shl bit));
      try
        if GzipDecompress(z, 100000) = s then
          fine := fine + 1
        else
          other := other + 1;
      except
        on E: EGzipError do ;
      end;
      z[i] := Chr(Ord(z[i]) xor (1 shl bit));
    end;
  Writeln('changed bits that are fine: ', fine, ', that give something else: ', other);

  { matches that end at the end, or a few bytes before it }
  Sum := 0;
  wrong := 0;
  for i := 0 to 600 do
  begin
    s := Some(i, 1 + i mod 5, 20 + i mod 60);
    z := Deflate(s, 1 + i mod 9);
    Sum := Crc32(IntToHex(Sum, 8) + z);
    if Inflate(z) <> s then
      wrong := wrong + 1;
  end;
  Writeln('each size to 600: ', wrong, ' wrong, their bytes: ', IntToHex(Sum, 8));
end.
