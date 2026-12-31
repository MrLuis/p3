# grpc

A gRPC server and its client, with one method of each of the four kinds: one
request and one answer, a stream of answers, a stream of requests, and both at
once. The calls are by [`netgrpc`](../../README.md#grpc), and the messages and
the service's classes are written by `p3proto` from
[`proto/greet.proto`](proto/greet.proto).

```sh
cd examples/grpc
p3                                             # builds bin/greeter
bin/greeter demo                               # server and client in one process
bin/greeter serve 50051                        # a server
bin/greeter call 127.0.0.1:50051 Ada Grace     # and its client
```

| File | Contents |
|---|---|
| `proto/greet.proto` | the messages and the service |
| `src/lib/greet_pb.pas` | what `p3proto` writes for it: do not change it by hand |
| `src/lib/greetserver.pas` | the server's methods: a class that overrides those of `TGreeterServer` |
| `src/greeter.pas` | the program: serves, or calls each method through `TGreeterClient` |

After a change to `greet.proto`, translate it again (`p3proto` is built once from
the source that comes with the unit library):

```sh
p3 --mode=objfpc -O2 LIB/pascal/tools/p3proto.pas -o p3proto   # LIB: p3's lib directory
./p3proto -I proto --out=src/lib greet.proto
```

Any other gRPC client can call it, for example `grpcurl`:

```sh
grpcurl -plaintext -proto proto/greet.proto -d '{"name": "Ada"}' \
  127.0.0.1:50051 greet.Greeter/SayHello
```
