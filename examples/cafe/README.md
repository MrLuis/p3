# cafe

Four programs that talk gRPC to each other, and a web page:

```
 bin/order    ──gRPC──►  bin/shop  ──gRPC──►  bin/kitchen
 a terminal                 ▲
                            │ gRPC
 a browser  ──JSON, WebSocket──►  bin/web
```

- The **kitchen** makes drinks, and tells how far each one is.
- The **shop** takes orders, has the kitchen make them, and keeps the board. It
  is a server and a client at once.
- **order** is a customer at a terminal.
- **web** serves the page, and calls the shop for it.

```sh
cd examples/cafe
p3 task kitchen && p3 task shop && p3 task order && p3 task web

bin/kitchen &                                # port 50052
bin/shop &                                   # port 50051
bin/web &                                    # http://127.0.0.1:8080/
bin/order 127.0.0.1:50051 Ada latte
```

Open the page and order at the terminal too: each order shows up on the board as
it goes on. Then try what goes wrong. Order tea. Stop the kitchen, or the shop,
and start it again: the others connect again by themselves.

| Program | Arguments, all optional but those of `order` |
|---|---|
| `kitchen` | `PORT CUPS PAUSE`: 50052, beans for 20 cups, 1500 ms for each stage |
| `shop` | `PORT KITCHEN_HOST:PORT`: 50051, 127.0.0.1:50052 |
| `web` | `PORT SHOP_HOST:PORT`: 8080, 127.0.0.1:50051 |
| `order` | `SHOP_HOST:PORT NAME DRINK` |

A port of 0 is any free one; each server prints the one it has.

## The page does not speak gRPC

Browsers do not let a script at the HTTP/2 frames and trailers that gRPC needs.
gRPC-Web is a protocol made for that, and [`netgrpc`](../../README.md#grpc) does
not have it. So `web` stands between the two:

| The page | `web` calls |
|---|---|
| `POST /orders` with `{"Customer": "Ada", "Drink": "latte"}` | `Shop.Order`; the answer has gRPC's status, and the HTTP status that goes with it |
| a WebSocket to `/board` | `Shop.Watch`, a stream: each `OrderState` becomes a text message in JSON. When the page is closed, the call is cancelled |

## Sources

| File | Contents |
|---|---|
| `proto/cafe.proto` | the messages, and the two services: `Shop` and `Kitchen` |
| `src/lib/cafe_pb.pas` | what `p3proto` writes for it: do not change it by hand |
| `src/kitchen.pas` | `Kitchen.Make`, a stream of answers |
| `src/shop.pas` | `Shop.Order` and `Shop.Watch`, and the calls to the kitchen |
| `src/lib/board.pas` | the orders and their stages, which many tasks change and wait for |
| `src/order.pas` | the terminal client |
| `src/web.pas`, `src/page.html` | the web server, and the page that is compiled into it |
| `src/lib/cafetools.pas` | what they share: the log, the ports |
| `p3.json` | a [task](../../README.md#tasks) for each program |

[`examples/grpc`](../grpc/README.md) shows how to run `p3proto` after a change to
the `.proto` file; here it is `./p3proto -I proto --out=src/lib cafe.proto`.

## Worth a look

- **An order goes on after its call.** `Shop.Order` answers when the kitchen has
  begun. What a call starts is cancelled when the call's time is over, so the
  rest is followed by a task of the program (`FollowAll`), which gets the
  kitchen's stream through a channel.
- **Slow watchers cost nothing.** The board keeps the last state of each order and
  not a queue for each watcher. Who is slow misses steps, and gets the latest one.
- **Errors keep their meaning.** The kitchen refuses tea with `INVALID_ARGUMENT`;
  the terminal shows that, and the page gets it with HTTP status 400.
- **Other sites stay out.** `web` takes orders only as `application/json`, and
  WebSockets only from its own page, so a page of another site cannot use them.

## Limits

Everything listens on 127.0.0.1, without TLS and without users. The board is in
memory: the orders are gone when the shop stops, and all of them stay until then.
