# vectorops

The lane operations of p3's vectors on six small jobs, each by a scalar loop
and by 128-bit vectors (no `-mcpu` needed):

| Job | Calls |
|---|---|
| clamp 1M singles to a range | `VectorMin`, `VectorMax` |
| sum of \|x\| of 1M integers | `VectorAbs`, `VectorSum` |
| length of 64K points | `VectorFma`, `VectorSqrt` |
| zero the pixels at or below a level | `VectorSelect`, `VectorAny`, `VectorAll` |
| byte swap of 256K words | `VectorShuffle`, one source |
| interleave two channels | `VectorShuffle`, two sources |

```sh
cd examples/vectorops
../p3 -O2 && bin/vectorops
```

The program first checks that the scalar loop and the vectors agree (the
data are whole numbers, so every sum and product is exact), then prints the
best of 7 rounds of each. At `-O2` LLVM vectorizes simple scalar loops too, so
the speedups are modest where the loop is simple (clamp, length, byte swap);
they are large where it is not (the sum of absolute values). Build with
`-mcpu=x86-64-v3` to see `VectorFma` become a single `vfmadd`.
