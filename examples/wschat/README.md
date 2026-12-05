# wschat

A chat room over WebSockets, with the `netws` unit on `netloop`'s event
loop.

```sh
cd examples/wschat
../p3 && bin/wschat           # or: bin/wschat --port 9000
```

Open http://127.0.0.1:8080/ in two browser windows and talk.

- `GET /` is the page (`src/lib/chatpage.pas`): plain HTTP from `nethttp`.
- The page's script opens a WebSocket on `/chat`, and `WsAcceptLoop`
  accepts it with three callbacks:
  - `OnOpen`: someone joins. They get a name, kept in `Ws.Data`.
  - `OnMessage`: a text message goes to everyone in the room, as JSON
    (`{"who": ..., "text": ...}`). A binary or overlong message closes that
    connection with 1008.
  - `OnClose`: they leave, and the room is told.

The server runs one loop. Every callback runs on that one thread, so the
list of connections needs no lock, and `SendText` can be called on any of
them. With several loops, each connection belongs to its own loop's
thread, so a broadcast would have to be handed to each loop to send there.
