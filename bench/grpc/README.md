# gRPC and Protocol Buffers

`grpcbench.pas` runs a server and a client of `netgrpc` in one process, over
loopback without TLS: the figures are of both ends together. Then it encodes and
decodes one message with `protobuf` and the same data with unit `json` (the
readers and writers of its generator): 50 lines of an order and 100 numbers.

```sh
build/bin/p3 --generator=json --mode=objfpc -O2 bench/grpc/grpcbench.pas -o /tmp/grpcbench
/tmp/grpcbench 2                  # 2 seconds for each figure
```

`bench_pb.pas` is what `p3proto` writes for `bench.proto`.

On an Apple M5 (2026-12-31, the middle one of three runs):

| Unary calls a second, on one channel | |
|---|---|
| 1 at once | 28335 |
| 10 at once | 56001 |
| 100 at once | 77348 |

| A stream of 64 kB messages | MB/s |
|---|---|
| from the server | 1961 |
| to the server | 1874 |

| One message | bytes | written a second | read a second |
|---|---|---|---|
| `protobuf` | 1843 | 270200 | 136100 |
| `json` | 4342 | 53450 | 102850 |

`protobuf` reads into new objects, one for each line of the order; the records of
`json` are in one array. A writer puts its bytes in a string one at a time, and
each looks whether the string is shared: an array of bytes took a third less, but
`p3 verify` cannot prove that yet (it stops at the elements of an array that is a
field), and the proofs of the writer count for more.
