"""Runs the programs of examples/cafe: cafe-check.py BIN_DIR

Starts the kitchen, the shop and the web server on free ports; orders at the
terminal and as the page does, and looks at the board through its WebSocket.
"""
import base64
import http.client
import json
import os
import socket
import struct
import subprocess
import sys

BIN = sys.argv[1]
LIMIT = 60
running = []


def program(name, *args):
    return [os.path.join(BIN, name), *map(str, args)]


def serve(name, *args):
    """starts a server; its port, from its first line"""
    p = subprocess.Popen(program(name, *args), stdout=subprocess.PIPE, text=True)
    running.append(p)
    line = p.stdout.readline().strip()
    assert line.startswith(name + " on port "), line
    return p, int(line.split()[-1])


def customer(title, *args):
    r = subprocess.run(program("order", *args), stdout=subprocess.PIPE, text=True, timeout=LIMIT)
    print(f"{title}: {' / '.join(s.strip() for s in r.stdout.splitlines())} [{r.returncode}]")


def post(title, body, kind="application/json"):
    c = http.client.HTTPConnection("127.0.0.1", web, timeout=LIMIT)
    c.request("POST", "/orders", body, {"Content-Type": kind})
    r = c.getresponse()
    print(f"{title}: {r.status} {r.read().decode()}")
    c.close()


class Board:
    """the page's WebSocket (RFC 6455): the server's short text messages"""

    def __init__(self, origin):
        self.s = socket.create_connection(("127.0.0.1", web), timeout=LIMIT)
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall((f"GET /board HTTP/1.1\r\nHost: 127.0.0.1:{web}\r\nOrigin: {origin}\r\n"
                        "Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n"
                        f"Sec-WebSocket-Key: {key}\r\n\r\n").encode())
        self.f = self.s.makefile("rb")
        self.status = int(self.f.readline().split()[1])
        while self.f.readline().strip():
            pass

    def message(self):
        """(opcode, payload)"""
        op, n = self.f.read(2)
        if n == 126:
            n = struct.unpack(">H", self.f.read(2))[0]
        return op & 15, self.f.read(n)

    def until(self, number, stage):
        """reads up to that line, whose stages only go up on the way"""
        last = -1
        while True:
            op, data = self.message()
            assert op == 1, (op, data)
            line = json.loads(data)
            if line["Number"] == number:
                assert line["Stage"] > last, (last, line)
                last = line["Stage"]
                if last == stage:
                    return line


try:
    # an order that takes longer than the 3 seconds that `order` gives Shop.Order:
    # they are for its answer, and the drink is made to the end
    _, slow_kitchen = serve("kitchen", 0, 1, 1700)
    _, slow_shop = serve("shop", 0, f"127.0.0.1:{slow_kitchen}")
    slow = subprocess.Popen(program("order", f"127.0.0.1:{slow_shop}", "Ann", "latte"),
                            stdout=subprocess.PIPE, text=True)
    running.append(slow)

    kitchen, kitchen_port = serve("kitchen", 0, 3, 100)
    shop, shop_port = serve("shop", 0, f"127.0.0.1:{kitchen_port}")
    _, web = serve("web", 0, f"127.0.0.1:{shop_port}")
    at = f"127.0.0.1:{shop_port}"

    r = subprocess.run(program("order", at, "Ada", "latte"), stdout=subprocess.PIPE, text=True,
                       timeout=LIMIT)
    lines = [s.strip() for s in r.stdout.splitlines()]
    # (a slow machine may miss a stage, but not the order of them, nor the last)
    rest = [s for s in ("grinding", "brewing", "ready") if s in lines[1:]]
    assert lines[1:] == rest, lines
    print(f"terminal: {lines[0]} / {lines[-1]} [{r.returncode}]")
    customer("terminal, tea", at, "Bob", "tea")
    customer("terminal, nobody", at, " ", "latte")

    board = Board(f"http://127.0.0.1:{web}")
    print("board:", board.status)
    print("board of another site:", Board("http://evil.example").status)
    print("ada:", board.until(1, 3))
    print("bob:", board.until(2, 4))
    post("page", '{"Customer":"Grace","Drink":"espresso"}')
    print("grace:", board.until(3, 3))
    post("page, tea", '{"Customer":"Bob","Drink":"tea"}')
    post("page, not JSON", "Bob")
    post("page, a form", "Customer=Bob", "application/x-www-form-urlencoded")
    post("page, the last beans", '{"Customer":"Niklaus","Drink":"cappuccino"}')
    post("page, no beans", '{"Customer":"Cy","Drink":"latte"}')

    kitchen.kill()
    kitchen.wait()
    customer("no kitchen", at, "Di", "latte")
    shop.kill()
    shop.wait()
    while (last := board.message())[0] == 1:
        pass
    print("no shop, board:", last[0], struct.unpack(">H", last[1][:2])[0], last[1][2:].decode())
    post("no shop, page", '{"Customer":"Ed","Drink":"latte"}')
    print("slow kitchen:", slow.communicate(timeout=LIMIT)[0].split()[-1], f"[{slow.returncode}]")
finally:
    for p in running:
        if p.poll() is None:
            p.kill()
            p.wait()
