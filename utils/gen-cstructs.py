# Writes tests/run/cstructs.pas, its C side tests/run/Inputs/cstructs.c and the expected output
# (computed here, not by the compilers): records of the shapes C APIs take by value
# (raylib's Vector2, Color, Rectangle, Texture2D, Matrix, ...), passed and returned.
#   python3 utils/gen-cstructs.py
import sys, os
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
# (name, [(ctype, fname, count or None, ptype)])
T = [
 ('V2',  [('float','x',None),('float','y',None)]),
 ('V3',  [('float','x',None),('float','y',None),('float','z',None)]),
 ('V4',  [('float','x',None),('float','y',None),('float','z',None),('float','w',None)]),
 ('Col', [('unsigned char','r',None),('unsigned char','g',None),('unsigned char','b',None),('unsigned char','a',None)]),
 ('Rect',[('float','x',None),('float','y',None),('float','w',None),('float','h',None)]),
 ('Mat', [('float','m',16)]),
 ('Tex', [('unsigned','id',None),('int','w',None),('int','h',None),('int','mip',None),('int','fmt',None)]),
 ('Img', [('void *','data',None),('int','w',None),('int','h',None),('int','m',None),('int','f',None)]),
 ('Cam2',[('float','a',None),('float','b',None),('float','c',None),('float','d',None),('float','e',None),('float','f',None)]),
 ('Coll',[('_Bool','hit',None),('float','dist',None),('float','p',3),('float','n',3)]),
 ('IF',  [('int','a',None),('float','b',None)]),
 ('D2',  [('double','a',None),('double','b',None)]),
 ('L2',  [('long','a',None),('long','b',None)]),
 ('F1',  [('float','a',None)]),
 ('C1',  [('unsigned char','c',None)]),
 ('S1',  [('short','s',None)]),
 ('PII', [('void *','p',None),('int','a',None),('int','b',None)]),
 ('F5',  [('float','a',None),('float','b',None),('float','c',None),('float','d',None),('float','e',None)]),
 ('Mix3',[('char','c',None),('double','d',None),('short','s',None)]),   # padding, mixed classes
]
PT = {'float':'Single','double':'Double','unsigned char':'Byte','unsigned':'Cardinal','int':'LongInt','short':'SmallInt','long':'Int64','void *':'Pointer','_Bool':'Boolean','char':'ShortInt'}
def flat(fs):
    out=[]
    for c,n,cnt in fs:
        if cnt: out += [(c,f'{n}[{i}]', f'{n}[{i}]') for i in range(cnt)]
        else: out.append((c,n,n))
    return out
# ---- C
c=['/* Generated for tests/run/cstructs.pas: C functions taking and returning structs by value. */','#include <stdbool.h>','#include <stdint.h>','']
for n,fs in T:
    c.append(f'typedef struct {{')
    for ct,fn,cnt in fs: c.append(f'  {ct if ct!="_Bool" else "bool"} {fn}' + (f'[{cnt}]' if cnt else '') + ';')
    c.append(f'}} {n};')
for n,fs in T:
    L=flat(fs)
    c.append(f'{n} {n}_make(int s) {{ {n} t; ' + ' '.join(
        (f't.{p} = (void *)(intptr_t)(s + {i+1});' if ct=='void *' else f't.{p} = ({ct if ct!="_Bool" else "bool"})(s + {i+1});') for i,(ct,p,_) in enumerate(L)) + ' return t; }')
    c.append(f'double {n}_sum({n} t) {{ return ' + ' + '.join(
        (f'(double)(intptr_t)t.{p}' if ct=='void *' else f'(double)t.{p}') for ct,p,_ in L) + '; }')
    c.append(f'{n} {n}_twice({n} t) {{ ' + ' '.join(
        (f't.{p} = (void *)((intptr_t)t.{p} * 2);' if ct=='void *' else f't.{p} = ({ct if ct!="_Bool" else "bool"})(t.{p} * 2);') for ct,p,_ in L) + ' return t; }')
    c.append(f'double {n}_mix(float f, {n} x, double d, {n} y, int i, {n} z) {{ return f + {n}_sum(x) * 10 + d * 100 + {n}_sum(y) * 1000 + i * 10000 + {n}_sum(z) * 100000; }}')
c.append('double many(Rect a, Rect b, Rect c, Rect d, V2 e, Rect f) { return Rect_sum(a) + 2 * Rect_sum(b) + 3 * Rect_sum(c) + 4 * Rect_sum(d) + 5 * V2_sum(e) + 6 * Rect_sum(f); }')
c.append('double manyi(PII a, PII b, PII c, PII d) { return PII_sum(a) + 2 * PII_sum(b) + 3 * PII_sum(c) + 4 * PII_sum(d); }')
c.append('bool cb_not(bool b) { return !b; }')
c.append('bool cb_pos(int x) { return x > 0; }')
c.append('double manyl(long a, L2 b, long c, L2 d, long e, L2 f, long g) { return a + L2_sum(b) * 2 + c * 3 + L2_sum(d) * 4 + e * 5 + L2_sum(f) * 6 + g * 7; }')
open(os.path.join(root,'tests/run/Inputs/cstructs.c'),'w').write('\n'.join(c)+'\n')
# ---- Pascal + expected
def val(ct,k):  # value of leaf k (1-based) with seed s -> number
    return k
def fmt(x):  # writeln(Double:0:1)
    return f'{x:.1f}'
p=['{ Records passed to and returned from C routines (struct by value): the C ABI of the target (registers,',
   '  memory, copies) for structs of every shape raylib and friends use; the C side is Inputs/cstructs.c.',
   '  REQUIRES: cc','  UNSUPPORTED: system-windows',
   '  RUN: mkdir -p %t.d && %cc -c %S/Inputs/cstructs.c -o %t.d/cstructs.o && ar rcs %t.d/libcstructs.a %t.d/cstructs.o',
   '  RUN: %p3 --mode=objfpc %s -L%t.d -o %t','  RUN: %t | diff - %S/cstructs.expected',
   '  RUN: %p3 --mode=objfpc -O2 %s -L%t.d -o %t.fast','  RUN: %t.fast | diff - %S/cstructs.expected','}','{$H+}','program cstructs;','type']
for n,fs in T:
    p.append(f'  T{n} = record')
    for ct,fn,cnt in fs:
        p.append(f'    {fn}: ' + (f'array[0..{cnt-1}] of ' if cnt else '') + PT[ct] + ';')
    p.append('  end;')
p.append('  TL2n = TL2;')
for n,fs in T:
    p.append(f"function {n}_make(s: LongInt): T{n}; cdecl; external 'cstructs';")
    p.append(f"function {n}_sum(t: T{n}): Double; cdecl; external 'cstructs';")
    p.append(f"function {n}_twice(t: T{n}): T{n}; cdecl; external 'cstructs';")
    p.append(f"function {n}_mix(f: Single; x: T{n}; d: Double; y: T{n}; i: LongInt; z: T{n}): Double; cdecl; external 'cstructs';")
p.append("function many(a, b, c, d: TRect; e: TV2; f: TRect): Double; cdecl; external 'cstructs';")
p.append("function manyi(a, b, c, d: TPII): Double; cdecl; external 'cstructs';")
p.append("function cb_not(b: Boolean): Boolean; cdecl; external 'cstructs';")
p.append("function cb_pos(x: LongInt): Boolean; cdecl; external 'cstructs';")
p.append("function manyl(a: Int64; b: TL2; c: Int64; d: TL2; e: Int64; f: TL2; g: Int64): Double; cdecl; external 'cstructs';")
p.append('var')
for n,fs in T: p.append(f'  {n}a, {n}b: T{n};')
p.append('begin')
exp=[]
def sumv(n,seed,mult=1):
    L=flat(dict(T)[n]); return sum((seed+i+1)*mult for i in range(len(L)))
for n,fs in T:
    L=flat(fs)
    p.append(f'  {n}a := {n}_make(10);')
    line=[]
    for i,(ct,pp,_) in enumerate(L):
        pn = pp.replace('[','[').replace(']',']')
        if ct=='void *': p.append(f"  write('{n}.{pp}=', PointerAddress({n}a.{pn}), ' ');"); line.append(f'{n}.{pp}={10+i+1}')
        elif ct=='_Bool': p.append(f"  write('{n}.{pp}=', {n}a.{pn}, ' ');"); line.append(f'{n}.{pp}=TRUE')
        elif ct in ('float','double'): p.append(f"  write('{n}.{pp}=', {n}a.{pn}:0:0, ' ');"); line.append(f'{n}.{pp}={10+i+1}')
        else: p.append(f"  write('{n}.{pp}=', {n}a.{pn}, ' ');"); line.append(f'{n}.{pp}={10+i+1}')
    p.append('  writeln;')
    exp.append(' '.join(line)+' ')
    p.append(f'  {n}b := {n}_twice({n}a);')
    p.append(f"  writeln('{n} sum ', {n}_sum({n}a):0:1, ' twice ', {n}_sum({n}b):0:1, ' mix ', {n}_mix(1.5, {n}a, 2.5, {n}b, 3, {n}a):0:1);")
    sa=sumv(n,10); sb=2*sa
    if n=='Coll': pass
    # Coll.hit: bool true = 1 even in doubled (1*2 = 2 -> bool true=1): handle
    if n=='Coll':
        # fields: hit(bool)=11->true(1), dist=12, p=13,14,15, n=16,17,18 ; twice: hit stays 1 (bool(2)=true=1)
        sa = 1+12+13+14+15+16+17+18
        sb = 1+2*(12+13+14+15+16+17+18)
    if n=='Col':
        sa = 11+12+13+14; sb = 22+24+26+28
    if n=='C1': sa=11; sb=22
    if n=='S1': sa=11; sb=22
    mix = 1.5 + sa*10 + 2.5*100 + sb*1000 + 3*10000 + sa*100000
    exp.append(f'{n} sum {fmt(sa)} twice {fmt(sb)} mix {fmt(mix)}')
p.append('  Reca := Reca;') if False else None
p.append("  writeln('many ', many(Rect_make(0), Rect_make(1), Rect_make(2), Rect_make(3), V2_make(4), Rect_make(5)):0:1);")
def rs(s): return sum(s+i+1 for i in range(4))
exp.append(f'many {fmt(rs(0)+2*rs(1)+3*rs(2)+4*rs(3)+5*(4+1+4+2)+6*rs(5))}')
p.append("  writeln('manyi ', manyi(PII_make(0), PII_make(1), PII_make(2), PII_make(3)):0:1);")
def ps(s): return sum(s+i+1 for i in range(3))
exp.append(f'manyi {fmt(ps(0)+2*ps(1)+3*ps(2)+4*ps(3))}')
p.append("  writeln('manyl ', manyl(1, L2_make(10), 2, L2_make(20), 3, L2_make(30), 4):0:1);")
def ls(s): return (s+1)+(s+2)
exp.append(f'manyl {fmt(1+ls(10)*2+2*3+ls(20)*4+3*5+ls(30)*6+4*7)}')
p.append("  writeln('bool ', cb_not(True), ' ', cb_not(False), ' ', cb_pos(5), ' ', cb_pos(-5));")
exp.append('bool FALSE TRUE TRUE FALSE')
p.append('end.')
open(os.path.join(root,'tests/run/cstructs.pas'),'w').write('\n'.join(p)+'\n')
open(os.path.join(root,'tests/run/cstructs.expected'),'w').write('\n'.join(exp)+'\n')
