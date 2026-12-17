# Arena benchmark

Unit arena's `TArena` against `New`/`Dispose`. `arenabench.pas` builds a
linked list of nodes, walks it and frees it, with `Dispose` for each node or
one `Reset` for all, and prints ns per node.

```sh
bench/arena/run.sh                   # 5 runs
P3=path/to/p3 bench/arena/run.sh 1
```

## Results

Linux ARM64 (a sandbox VM), p3 (the C++ compiler), -O2, no `{$heapstats}`,
median of five runs.

| Node, list length | New/Dispose (ns) | TArena (ns) | |
|---|---:|---:|---:|
| 24 B, 100 | 20.0 | 4.8 | 4.2x |
| 24 B, 10,000 | 20.7 | 5.2 | 4.0x |
| 24 B, 1,000,000 | 21.2 | 5.8 | 3.7x |
| 256 B, 100 | 33.2 | 9.5 | 3.5x |
| 256 B, 100,000 | 57.6 | 15.2 | 3.8x |

The program does little but allocate and free, all nodes are freed together
and there is one thread: a real program gains less, and one with mixed
lifetimes may not suit an arena.
