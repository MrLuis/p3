# Profiling p3 programs

p3 builds native programs, so the usual profilers work on them. This page shows
how to build for profiling and how to use `perf` and samply.

| Platform | Use |
|---|---|
| Linux | `perf` or samply |
| macOS | samply, or Instruments |
| Windows | samply or Windows Performance Analyzer |

`p3 profile` with samply has been run on Linux x86-64 and on macOS, and `perf`
on Linux x86-64. Nothing here has been tried on Windows yet.

## p3 profile

```sh
p3 profile app.pas                   # build and run under a profiler
p3 profile                           # the project's "main"
p3 profile --task=server -- 8080     # a task's settings; after "--", the program's arguments
```

It builds the program as `<program>.profile` (your usual build is left alone)
with `-g`, `--fno-omit-frame-pointer` and `-O2`, unless the command line or
`p3.json` gives a level (on Windows also `--debug-format=codeview`), and runs
it under samply. On Linux without samply it uses `perf`, prints the routines
that took the most time, and keeps the recording in
`<program>.profile.perf.data`.

| Option | Meaning |
|---|---|
| `--profiler=samply\|perf` | the profiler to use |
| `--save=FILE` | record to `FILE` and open nothing, for a server |
| other options | the compiler's: `-O3`, `-d NAME`, `--task=NAME` |
| `-- args` | the program's arguments |

`P3_SAMPLY` and `P3_PERF` name the profilers when they are not on the `PATH`.
`p3 profile` is in p3 0.1.4-rc.3 and newer.

The rest of this page does the same by hand.

## Profiling one benchmark

A [benchmark](../README.md#benchmarks-p3-bench) is a good thing to profile:
it repeats the code of interest, and nothing else.

```sh
p3 profile --bench=parsebench.ParseSmall          # the project's "benches"
p3 profile --bench=ParseSmall --time=10 benches   # a part of the name is enough
```

It builds `./parsebench.ParseSmall.profile` (a size is added with a `-`), with
the same flags as above, and records it while the benchmark runs for `--time`
seconds (5). `--profiler` and `--save` work as above.

## Build for profiling

```sh
p3 -O2 -g --fno-omit-frame-pointer app.pas -o app
```

- `-O2`: measure what you ship.
- `-g`: source lines, and the names of inlined routines.
- `--fno-omit-frame-pointer`: every routine keeps its frame pointer, so a
  profiler can follow the stack cheaply (p3 0.1.4-rc.2 or newer). Over the
  programs in `bench/` it cost about 1% of run time, and at most 5%.

With a [project file](../README.md#the-project-file-p3json), put it in a task
and build with `p3 task profile`:

```json
{
  "main": "src/app.pas",
  "output": "app",
  "tasks": [
    { "name": "profile", "optimize": 2, "debug": true,
      "params": "--fno-omit-frame-pointer" }
  ]
}
```

## Linux: perf

Install it (`linux-perf` on Debian, `linux-tools-generic` on Ubuntu, `perf` on
Fedora), and let ordinary users sample (until the next reboot):

```sh
sudo sysctl kernel.perf_event_paranoid=1
```

Containers often block `perf` even so.

```sh
perf stat ./app          # totals: time, cycles, instructions, cache misses
perf record -g ./app     # sample, with stacks, into perf.data
perf report              # browse it
```

Other views of the same recording:

```sh
perf report --stdio --no-children -g none      # time in each routine itself
perf report --stdio --children -g none         # including what it calls
perf report --no-children -g none --sort sym,srcline   # by source line
perf annotate -s pas.work                      # one routine's source and assembly
```

If you cannot rebuild with the frame pointer flag, `perf record
--call-graph=dwarf` gets the stacks from the debug information. Its files are
much larger.

## samply

[samply](https://github.com/mstange/samply) records a program and shows the
result in the [Firefox Profiler](https://profiler.firefox.com/): call tree,
flame graph, timeline and source. It runs on Linux, macOS and Windows; see its
page for installation (with Homebrew: `brew install samply`).

```sh
samply record ./app
```

It serves the profile from your machine; nothing is uploaded unless you ask.

- **Linux** needs the same `perf_event_paranoid` setting as `perf`, and records
  CPU time only: a program waiting for a socket or a lock looks idle.
- **macOS:** with `-g`, p3 writes `app.dSYM` next to the program; keep them
  together.
- **Windows:** build with `--debug-format=codeview`, which writes `app.pdb`.
  samply also needs the Windows Performance Toolkit and elevation.

To profile on a server and look at it on your own machine, forward a port:

```sh
ssh -t -L 3000:127.0.0.1:3000 user@server 'samply record --no-open --port 3000 ./app'
```

Open the `https://profiler.firefox.com/...` link it prints, in Firefox or
Chrome (Safari cannot load a local profile).

## Reading the results

**Routine names.** samply reads the debug information, so with `-g` and the
frame pointer flag (as `p3 profile` builds) it shows a unit's routine as
`unit.routine`, such as `ua.work`, and a method as `TRunner.Step`.

`perf` shows symbols instead: `pas.` and the name in lower case, without the
unit (`pas.work`, `pas.trunner.step`). Two units that each have a `work` show as
`pas.work` and `pas.work.1`; tell them apart by source file
(`--sort sym,srcline`).

**Missing routines.** At `-O2` small routines are inlined into their callers.
Marking one `[NoInline]` shows it by itself, but changes what you measure.

**Short runs.** A program that runs for less than a second gets few samples.
Give it more work.

## Memory

`{$heapstats report}` and `{$heapstats debug}` are built in and work on every
platform: see [Heap statistics](../README.md#heap-statistics).

On Linux, [Valgrind](https://valgrind.org/) also works on p3 programs, and
names the Pascal lines that allocated a block or misused it:

```sh
p3 -g app.pas -o app
valgrind --leak-check=full ./app                 # leaks and bad accesses
valgrind --tool=massif ./app && ms_print massif.out.*   # heap use over time
```

These were run on Linux ARM64.

- **Build with `-g`.** Without it a stack stops inside the runtime
  (`__pas_new`), and does not say who allocated.
- **Look for leaks without optimization.** At `-O2` a global that the optimizer
  removed leaves its string or array reported as "definitely lost" at the end of
  the program.
- **Use it without `{$heapstats debug}`.** That mode finds these errors itself,
  and keeps freed blocks, so Valgrind no longer sees them.
- **Not found:** a read of a block from `New` before anything was stored (the
  block is zeroed), and a use of a `TArena` block after `Reset` (the C library
  sees one large block).
- A program under Valgrind runs many times slower.

[heaptrack](https://github.com/KDE/heaptrack) records every allocation with the
stack that made it, and is much faster than Valgrind. It does not find bad
accesses.

```sh
p3 -g app.pas -o app
heaptrack ./app                     # writes heaptrack.app.<pid>.gz (or .zst)
heaptrack_print heaptrack.app.*     # or heaptrack_gui, to browse it
```

- With p3 0.1.4-rc.2 or older, a program that allocates a lot takes minutes
  under heaptrack: its routines had unwind tables only in the debug
  information.
- The peak and the leaked bytes include what the C and C++ libraries allocate
  for themselves (the peak of a small program is mostly that), and what globals
  still hold at the end.
- Like Valgrind, it sees a `TArena` as its large blocks.

## Other tools

- **Profile-guided optimization:** `--fprofile-instr-generate` and
  `--fprofile-instr-use`; see
  [compiler parameters](compiler-params-and-directives.md#compiler-parameters).
