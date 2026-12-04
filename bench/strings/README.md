# String routines benchmark

The routines of the unit library that scan bytes, on short and long
inputs, in ns per call: substring search (PosEx, StringReplace),
CompareStr, CompareText, UpperCase, LowerCase, TStringList.Text (line
splitting), nethttp's HttpParseRequest. `run.sh` builds `strbench.pas`
twice, with the units of the working tree and with those of a commit, and
runs both:

```sh
bench/strings/run.sh                 # against main
bench/strings/run.sh HEAD~4 1        # another commit, 1 second per routine
```

## Results

Apple M5, -O2, two runs each (best of each run); `main` before the 16-byte
scans (vector[16] of Byte, lane comparisons, VectorMask,
CountTrailingZeros), then with them. "short" strings are under 32 bytes,
where the routines keep their byte-by-byte code.

| Routine, input | before (ns) | with SIMD (ns) | |
|---|---:|---:|---:|
| PosEx, 19 bytes | 12.6 / 17.8 | 5.1 / 5.2 | 2.9x |
| PosEx, 61 bytes | 23.9 / 23.4 | 8.5 / 8.5 | 2.8x |
| PosEx, 120 KB | 62800 / 62800 | 8300 / 9150 | 7.2x |
| StringReplace, short | 79.8 / 80.4 | 71.6 / 70.2 | 1.1x |
| StringReplace, 120 KB | 128500 / 128450 | 21250 / 21250 | 6.0x |
| CompareStr, 64 bytes | 6.7 / 6.7 | 5.7 / 5.8 | 1.2x |
| CompareStr, 1 KB | 68.4 / 69.2 | 48.0 / 48.0 | 1.4x |
| CompareText, short | 9.9 / 9.9 | 10.1 / 11.2 | 0.93x |
| CompareText, 1 KB | 73.6 / 62.4 | 47.8 / 48.6 | 1.4x |
| UpperCase, short | 39.0 / 39.4 | 42.1 / 42.1 | 0.93x |
| UpperCase, 120 KB | 65050 / 64350 | 8600 / 8500 | 7.6x |
| UpperCase, 120 KB, nothing to change | 75900 / 75850 | 4400 / 4400 | 17x |
| LowerCase, 120 KB | 63950 / 63650 | 8550 / 8550 | 7.5x |
| TStringList.Text, 2000 lines | 170800 / 170200 | 78000 / 77200 | 2.2x |
| HttpParseRequest, 8 headers | 1022 / 1007 | 377 / 369 | 2.7x |

The short CompareText and UpperCase cost about 1-3 ns more: the test of
the length, and (UpperCase) the long path being in the routine, although
not taken; the byte-by-byte code they run is the one they had.

## AVX2 passes (x86-64)

`compare.py` is the same comparison on a machine, steadier: it alternates
two builds of `strbench.pas`, one with the units of a commit and one with
the working tree's, both compiled from source and for the generic CPU (no
`-mcpu`), and keeps the best of several runs.

```sh
python3 bench/strings/compare.py build/bin/p3 origin/main 0.3 9
```

AMD Ryzen 7 7840HS (self-hosted runner), -O2, best of 9 runs of 0.3 s,
`main` against the 32-byte AVX2 passes (`rtl/simdscan.pas`), which a program
built with no options runs where the processor has AVX2, from 128 bytes up:

| Routine, input | main (ns) | AVX2 passes (ns) | |
|---|---:|---:|---:|
| PosEx, 19 bytes | 3.5 | 3.7 | 0.95x |
| PosEx, 61 bytes | 6.1 | 5.8 | 1.05x |
| PosEx, 120 KB | 6150 | 3250 | 1.9x |
| StringReplace, 120 KB | 47850 | 45400 | 1.05x |
| CompareStr, short | 1.2 | 1.0 | 1.2x |
| CompareStr, 64 bytes | 2.8 | 3.3 | 0.85x |
| CompareStr, 1 KB | 33.6 | 20.0 | 1.7x |
| CompareText, 1 KB | 33.4 | 21.0 | 1.6x |
| UpperCase, short | 18.3 | 18.9 | 0.97x |
| UpperCase, 120 KB | 7950 | 6100 | 1.3x |
| UpperCase, 120 KB, nothing to change | 3550 | 1800 | 2.0x |
| LowerCase, 120 KB | 7750 | 6250 | 1.2x |
| TStringList.Text, 2000 lines | 55200 | 52600 | 1.05x |
| HttpParseRequest, 8 headers | 218 | 217 | 1.0x |

StringReplace, DupeString, ReverseString, AddChar and LoadFromFile are
dominated by copying and allocation, which the passes do not change.

Two lessons from the first version, which measured 0.3x on short
CompareStr: a test and a call put into a small routine (CompareStr, PosEx)
can make it too big for LLVM to expand into its callers, or put a frame on
its fast path. The hand-off to the AVX2 pass is now a call in a `[NoInline]`
routine of its own, after the first 128 bytes have been compared 16 at a
time. The 64-byte CompareStr pays for that call (0.5 ns). On a processor
without AVX2 (checked on ARM) the same code is as fast as `main`, and the
unrolled 16-byte loops that now run after the first 128 bytes are faster
(CompareStr 1 KB 1.35x on Apple silicon).

