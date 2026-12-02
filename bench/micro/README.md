# Micro benchmark: small routines of the unit library

ns per call (best of several runs) of the routines in Tier D of
`localdocs/todo.md`: math, `TryStrToFloat`, `LastDelimiter`,
`ChangeFileExt`, `TStringList`, `TList`, `Format`, nethttp's helpers and
skipping a JSON container. `run.sh` builds `microbench.pas` twice, with the
units of the working tree and with those of a commit, and runs both:

```sh
bench/micro/run.sh                 # against main
bench/micro/run.sh HEAD~1 1        # another commit, 1 second per routine
```

Runs differ by 2 to 7 percent; a change under 10 percent is noise unless it
shows in every run. A routine that is only called (not changed) can still
move: `MinValue+MaxValue` went 877 -> 1287 ns once with identical code, a
placement effect of the benchmark binary.

## Results of the Tier D pass

Linux aarch64, -O2, best of three runs of each build.

| Routine | before (ns) | after (ns) | |
|---|---:|---:|---:|
| LastDelimiter, 40-byte path | 26.4 | 4.3 | 6.1x |
| HttpHtmlEscape, 61 bytes | 199.0 | 126.7 | 1.6x |
| TryStrToFloat | 52.9 | 38.6 | 1.4x |
| AddStrings, 200 items | 2043 | 1892 | 1.08x |
| AddStrings, 5000 items | 48590 | 46410 | 1.05x |

The other rows do not move (Min/Max, IntPower, IsInfinite, Sum, UpperCase,
ChangeFileExt, ForceDirectories, IndexOfName, TList, Format, HttpContentType,
HttpSafePath, skipping a JSON container). The `bench/strings`, `bench/json`
and `bench/netasync` suites do not change either: the routines above are not
on their hot paths.
