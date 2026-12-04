# simd

SIMD in p3 on two small jobs, each done three ways: counting the bytes equal
to a value in 1 MB, and the dot product of two arrays of 16384 doubles, and
of 16384 singles (eight to a `ymm` register, so about twice the work per
instruction of the double version).

| Way | Count | Dot product |
|---|---|---|
| scalar loop | `CountScalar` | `DotScalar` |
| 128-bit vectors, any processor | `Count16`: `vector[16] of Byte` | `Dot2`: `vector[2] of Double` |
| 256-bit vectors, AVX2 where there is | `Count32`: `vector[32]` | `Dot4`: `vector[4]`; singles: `Dot8S`: `vector[8]` |

The program is built for the generic CPU (no `-mcpu`): it runs on every
x86-64 and AArch64 processor. `Count32` and `Dot4` are marked
`[Target('avx2')]`, so they use `ymm` registers whatever the program is built
for, and `CountWide` and `DotWide` call them only when `CpuHas(cfAVX2)` says
the processor has AVX2 (otherwise the 128-bit ones). On an ARM processor the
mark does nothing and the same source builds.

```sh
cd examples/simd
../p3 -O2 && bin/simd        # results, then the timings
bin/simd off                 # CpuDisable(cfAVX2): the generic path
```

It prints that every way gives the same answers (the numbers are whole, so
the sums are exact in any order), then the best of 7 rounds of each way, and
the speed against the scalar loop. The README's "SIMD vectors" section
explains the language side: `VectorLoad`, `VectorMask`, lane arithmetic and
`-mcpu`.
