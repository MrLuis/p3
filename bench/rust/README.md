# The Rust ports of p3's benches (optimization3.md item 7)

Faithful ports of `bench/ansistr.pas`, `bench/lexer.pas`,
`bench/intloops.pas`, `bench/dynarrays.pas` and `bench/reals.pas`, with
the values printed identical to the Pascal benches' (checked against
the `.expected` files), plus `vectors.rs`, the port of the SIMD-vector
bench `bench/vectors.pas` (llvm-23.md LB-6): the whole-vector chain is
written lane by lane (stable Rust arrays have no vector arithmetic;
LLVM sees the same `<4 x ...>`), the integer lanes are wrapping_* (p3's
vector lanes are unchecked), and the accumulator of the integer chain
goes through `black_box(p)` per pass (p3's chains live in global
slots, so its LLVM keeps the loop's code; the register-only Rust one
would be constant-folded away). Each builds with:

    rustc -O -C overflow-checks=on NAME.rs -o NAME

(`-C overflow-checks=on` matches p3's checked `-O2`.) Where the port
chooses a shape the Pascal source cannot (`&text[start..i]` slices,
`Vec::push`'s headroom), the file says so in a comment.

## slotmap (cargo, the `slotmap` crate)

`bench/slotmapbench.pas` (p3's `TSlotMap`, rtl/slotmap.pas) against
`slotmap/`, a Cargo project on the `slotmap` crate (1.1.1, pinned; a
`DefaultKey` is 8 bytes, as `TSlotKey`). Both fill a map of 500000 values,
churn it (4 million times: remove a random value, insert another), look every
value up by key 40 times, ask for the 4 million stale keys (none is valid) and
go through the values 40 times, and print the same sums (checked against
`bench/slotmapbench.expected`). Build and run:

    p3 --mode=objfpc -O2 bench/slotmapbench.pas -o slotmapbench-p3
    (cd bench/rust/slotmap && cargo build --release)
    ./slotmapbench-p3; bench/rust/slotmap/target/release/slotmapbench

(`overflow-checks = true` in the profile, as p3's checked `-O2`.) The lookup
loop uses `Map[Key]`, the natural form. Its failure (the exception and the
string built for it) is in a routine of its own, `NoValue`: with the `raise`
inline, `Map[Key]` took three times as long as `TryGet` or `Ref`.
