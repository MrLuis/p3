{$macro on}
{$if CompilerVersion >= 18.5} a1 {$else} BAD {$ifend}
{$if COMPILERVERSION < 32} a2 {$else} BAD {$ifend}
{$if CompilerVersion > 18} a3 {$ifend}
{$if (CompilerVersion = 18.5) and (RTLVersion < 20.0)} a4 {$ifend}
{$if CompilerVersion in [18.0..18.9, 21]} a5 {$ifend}
{$if CompilerVersion in [15, 17..18]} BAD {$ifend}
{$if declared(CompilerVersion) and not defined(CompilerVersion)} a6 {$ifend}
{$if declared(RTLVersion)} a7 {$ifend}
{ reals in general; an integer beside a real becomes one }
{$if 1.5 > 1} b1 {$ifend}
{$if (1.5 + 1 = 2.5) and (3 - 0.5 = 2.5) and (2 * 1.25 = 2.5) and (-1.5 < -1)} b2 {$ifend}
{$if 2 in [1..3]} b3 {$ifend}
{$define ver := 24.0}
{$if (ver >= 23) and (ver < 24.5)} b4 {$ifend}
{ a macro of the name goes first }
{$define CompilerVersion := 33}
{$if CompilerVersion = 33} c1 {$ifend}
{$if RTLVersion = 18.5} c2 {$ifend}
