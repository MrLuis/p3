{ SizeOf is a constant (static asserts, const, array bounds): Sema's value
  is the one the code generator gives the same variable. The sizes themselves
  differ between targets, so only agreement is printed.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/sizeof-const.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/sizeof-const.expected
}
program sizeof_const;
type
  TEnum = (a, b, c);
  TSub = 1..10;
  TPlain = record x: byte; y: longint; z: byte; end;
  TPacked = packed record x: byte; y: longint; z: byte; end;
  {$packrecords 2}
  TTwo = record x: byte; y: double; z: byte; end;
  {$packrecords default}
  TBits = bitpacked record a: boolean; b: 0..7; c: word; d: boolean; end;
  TVar = record
    k: byte;
    case tag: TEnum of
      a: (i: longint);
      b: (d: double);
      c: (s: string[10]);
  end;
  TUnion = record case longint of 0: (q: int64); 1: (bytes: array[0..11] of byte); end;
  TArr = array[1..3] of TPlain;
  TBitArr = bitpacked array[0..10] of boolean;
  TSet = set of TEnum;
  TBigSet = set of byte;
  TMidSet = set of 0..40;
  TShort = string[7];
  TPtr = ^TPlain;
  TDyn = array of longint;
  TProc = procedure of object;
  TObj = class x: longint; end;
  TVec = vector[4] of single;
  TBig = record s: TBigSet; c: char; v: TVec; end;
  TEmpty = record end;
const
  SPlain = SizeOf(TPlain);
  SPacked = SizeOf(TPacked);
  STwo = SizeOf(TTwo);
  SBits = SizeOf(TBits);
  SVar = SizeOf(TVar);
  SUnion = SizeOf(TUnion);
  SArr = SizeOf(TArr);
  SBitArr = SizeOf(TBitArr);
  SSet = SizeOf(TSet);
  SBigSet = SizeOf(TBigSet);
  SMidSet = SizeOf(TMidSet);
  SShort = SizeOf(TShort);
  SPtr = SizeOf(TPtr) + SizeOf(TDyn) * 100 + SizeOf(TObj) * 10000;
  SProc = SizeOf(TProc);
  SVec = SizeOf(TVec);
  SBig = SizeOf(TBig);
  SEmpty = SizeOf(TEmpty);
  SPrim = SizeOf(longint) + SizeOf(int64) * 100 + SizeOf(TSub) * 10000;
var
  buf: array[1..SizeOf(TPlain)] of byte;
procedure show(const name: string; c, r: int64);
begin
  if c <> r then writeln('MISMATCH ', name, ' const ', c, ' run ', r)
  else writeln(name, ' ok');
end;
procedure p(var o: array of longint);
begin
  writeln('open ', SizeOf(o));
end;
var
  vp: TPlain; vk: TPacked; vt: TTwo; vb: TBits; vv: TVar; vu: TUnion; va: TArr;
  vba: TBitArr; vs: TSet; vbs: TBigSet; vms: TMidSet; vsh: TShort; vvc: TVec;
  vbg: TBig; ve: TEmpty; l: array[0..2] of longint;
  vp2: TPtr; vdyn: TDyn; vobj: TObj; vproc: TProc; vq: int64; vsub: TSub;
begin
  show('plain', SPlain, SizeOf(vp));
  show('packed', SPacked, SizeOf(vk));
  show('two', STwo, SizeOf(vt));
  show('bits', SBits, SizeOf(vb));
  show('variant', SVar, SizeOf(vv));
  show('union', SUnion, SizeOf(vu));
  show('array', SArr, SizeOf(va));
  show('bitarray', SBitArr, SizeOf(vba));
  show('set', SSet, SizeOf(vs));
  show('bigset', SBigSet, SizeOf(vbs));
  show('midset', SMidSet, SizeOf(vms));
  show('short', SShort, SizeOf(vsh));
  show('vector', SVec, SizeOf(vvc));
  show('big', SBig, SizeOf(vbg));
  show('empty', SEmpty, SizeOf(ve));
  show('pointers', SPtr, SizeOf(vp2) + SizeOf(vdyn) * 100 + SizeOf(vobj) * 10000);
  show('method pointer', SProc, SizeOf(vproc));
  show('ordinals', SPrim,
       SizeOf(l[0]) + SizeOf(vq) * 100 + SizeOf(vsub) * 10000);
  show('bound', SPlain, SizeOf(buf));
  l[0] := 0;
  writeln('done');
  p(l);
end.
