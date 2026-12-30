# HTTP layer benchmark

nethttp and netrouter without sockets: routing with 300 literal routes,
the request parser on a head delivered in 64-byte pieces, on a chunked
body of 400 chunks delivered in 512-byte pieces and on 200 pipelined
requests, building an answer with 12 headers and 60 writes, and query /
header lookups. ns per call. `run.sh` builds it twice, with the units of
the working tree and with those of a commit, and runs both:

```sh
bench/http/run.sh                 # against main
bench/http/run.sh HEAD~3 1        # another commit, 1 second per case
```

(`P3=<compiler>` to use another p3.)

## HTTP/2 against HTTP/1.1

`h2bench.pas` runs `nethttp`'s async server and small clients in one process,
over loopback: HTTP/1.1 with one connection for each request at once, HTTP/2
with one connection for all.

```sh
build/bin/p3 --mode=objfpc -O2 bench/http/h2bench.pas -o /tmp/h2bench
/tmp/h2bench 2                    # 2 seconds per case
```

Requests a second on an Apple M5 (2026-12-30, other work on the machine):

| | 1 at once | 100 at once | 100 kB, 1 at once | 100 kB, 100 at once |
|---|---|---|---|---|
| HTTP/1.1 | 33268 | 96650 | 18314 | 51264 |
| HTTP/2 | 18727 | 79073 | 6839 | 12877 |
| HTTP/1.1, TLS | 16127 | 103658 | 144 | 1038 |
| HTTP/2, TLS | 14662 | 75950 | 144 | 288 |

One HTTP/2 connection is one reader and one writer, so its large bodies use
fewer cores than 100 connections do. With TLS the ciphers of `nettls` set the
speed of large bodies, in both.
