#!/usr/bin/env python3
# Runs a transcript against a language server and prints what it sent back.
#
#   lsp-session.py SERVER ROOT TRANSCRIPT [server options...]
#
# TRANSCRIPT has one thing per line:
#   a JSON message to send ("@ROOT@" is the root directory's path, "@URI@"
#   its file: URI; a request, with an "id", waits for its response);
#   "wait METHOD [N]": wait for N (1) notifications of that method;
#   "sleep MS"; a line starting with "#" or blank: ignored;
#   "write PATH TEXT": write the file PATH under ROOT ("\n" in TEXT is a new
#   line), as another program would;
#   "trace": print the analyses made since the last "trace" (the server run
#   with P3_LSP_TRACE set says which).
# Every message the server sent is printed as one line of JSON with sorted
# keys, the root replaced by @ROOT@; then "exit: CODE" once the input is
# closed and the server has ended.
import json
import pathlib
import subprocess
import sys
import threading
import time

server, root, transcript = sys.argv[1:4]
extra = sys.argv[4:]
root = str(pathlib.Path(root).resolve())
uri = pathlib.Path(root).as_uri()
posix = root.replace("\\", "/")

proc = subprocess.Popen([server] + extra, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE)
received = []
cond = threading.Condition()

def reader():
    out = proc.stdout
    while True:
        length = None
        while True:
            line = out.readline()
            if not line:
                return
            line = line.strip()
            if not line:
                break
            if line.lower().startswith(b"content-length:"):
                length = int(line.split(b":")[1])
        body = out.read(length)
        with cond:
            received.append(json.loads(body))
            cond.notify_all()

t = threading.Thread(target=reader, daemon=True)
t.start()

analysed = []

def errors():
    for line in proc.stderr:
        text = line.decode(errors="replace").strip()
        if text.startswith("p3-lsp: analysed "):
            with cond:
                analysed.append(text.replace("\\", "/").rsplit("/", 1)[-1])

threading.Thread(target=errors, daemon=True).start()

def send(msg):
    body = json.dumps(msg).encode()
    proc.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
    proc.stdin.flush()

def wait_for(pred, what, timeout=30):
    end = time.time() + timeout
    with cond:
        while not pred(None):
            left = end - time.time()
            if left <= 0:
                print("TIMEOUT waiting for " + what)
                sys.exit(3)
            cond.wait(left)

seen = {}  # method -> count consumed by waits

def wait_method(method, n):
    def ok(_):
        return sum(1 for m in received if m.get("method") == method) >= seen.get(method, 0) + n
    wait_for(ok, method)
    seen[method] = seen.get(method, 0) + n

for line in open(transcript, encoding="utf-8"):
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    if line.startswith("wait "):
        parts = line.split()
        wait_method(parts[1], int(parts[2]) if len(parts) > 2 else 1)
    elif line.startswith("write "):
        _, path, text = line.split(" ", 2)
        pathlib.Path(root, path).write_text(text.replace("\\n", "\n"), encoding="utf-8")
    elif line == "trace":
        time.sleep(0.3)
        with cond:
            print("analysed:", " ".join(analysed) or "nothing")
            analysed.clear()
    elif line.startswith("sleep "):
        time.sleep(int(line.split()[1]) / 1000.0)
    else:
        text = line.replace("@URI@", uri).replace("@ROOT@", posix)
        msg = json.loads(text)
        send(msg)
        if "id" in msg and "method" in msg:
            mid = msg["id"]
            wait_for(lambda _: any(m.get("id") == mid and "method" not in m for m in received), "response " + str(mid))

proc.stdin.close()
try:
    code = proc.wait(timeout=30)
except subprocess.TimeoutExpired:
    proc.kill()
    code = -9
t.join(timeout=5)

def norm(v):
    s = json.dumps(v, sort_keys=True, separators=(", ", ": "))
    return s.replace(uri, "@URI@").replace(posix, "@ROOT@")

for m in received:
    print(norm(m))
print("exit: %d" % code)
