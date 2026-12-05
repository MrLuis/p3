# sme

`C := A * B` for two 256 x 256 matrices of singles, four ways:

| Way | How | Needs |
|---|---|---|
| scalar | three loops | nothing |
| `vector[4] of Single` | four columns of a row of C at a time, `VectorFma` | nothing (SSE2, NEON) |
| SVE | `vector[*] of Single`, `VectorWhile` masks for the tail | `[Target('sve')]`, `CpuHas(cfSVE)` |
| SME | one outer product (`TileMopa`) per step into a tile of ZA | `[LocallyStreaming, NewZA, Target('sme')]`, `CpuHas(cfSME)` |

```sh
cd examples/sme
../p3 -O2 && bin/sme
bin/sme off      # without SVE and SME, on a machine that has them
```

The program is built for the generic CPU: the SVE and SME routines carry
their own target features, and the program calls them only after `CpuHas`
says the processor has the extension. On x86-64 they are not compiled at all
(`{$IFDEF CPUAARCH64}`), and the program runs the first two ways.

The SME way keeps a block of C, as many rows and columns as the streaming
vector length holds (4 to 16 singles), in tile 0 of ZA: step K adds column K
of A (a vector, because A is also kept transposed) times row K of B to it, and
the block is stored row by row at the end. `[LocallyStreaming]` makes the
routine switch to streaming mode itself, so it is called like any other
routine; `[NewZA]` gives it an empty ZA.

The data are small whole numbers, so every sum is exact and the ways agree
exactly; the program says so before it prints the best of 3 times of each.
Under `qemu-aarch64 -cpu max,sme=on` the times mean nothing (it emulates the
instructions), but the answers do.
