#!/usr/bin/env python3
# Applies the WorkspaceEdit of one response of an lsp-session.py output to the
# files under a root, for tests that rename (or take a quick fix) and then
# compile. A list of code actions: the first one's edit; a resolved code
# action: its edit.
#
#   apply-edits.py ROOT OUTPUT ID
#
# OUTPUT is what lsp-session.py printed ("@URI@" stands for the root's file: URI;
# positions are UTF-8 columns, as the transcripts ask for). Exits 1 if the
# response has no edits.
import json
import sys

root, output, rid = sys.argv[1], sys.argv[2], int(sys.argv[3])
edits = None
renames = []
for line in open(output, encoding="utf-8"):
    if not line.startswith("{"):
        continue
    msg = json.loads(line)
    if msg.get("id") == rid and "result" in msg and msg["result"]:
        r = msg["result"]
        if isinstance(r, list):
            edits = r[0]["edit"].get("changes")
        elif "documentChanges" in r:  # text edits, then files to rename
            edits = {}
            for c in r["documentChanges"]:
                if "textDocument" in c:
                    edits.setdefault(c["textDocument"]["uri"], []).extend(c["edits"])
                elif c.get("kind") == "rename":
                    renames.append((c["oldUri"], c["newUri"]))
        else:
            edits = r.get("changes") or r.get("edit", {}).get("changes")
if not edits:
    print("no edits in response %d" % rid)
    sys.exit(1)
for uri, changes in edits.items():
    path = root + uri.replace("@URI@", "")
    text = open(path, encoding="utf-8", newline="").read()
    lines = text.split("\n")
    starts = [0]
    for l in lines[:-1]:
        starts.append(starts[-1] + len(l.encode("utf-8")) + 1)
    data = text.encode("utf-8")

    def offset(p):
        return starts[p["line"]] + p["character"]

    for c in sorted(changes, key=lambda c: offset(c["range"]["start"]), reverse=True):
        b, e = offset(c["range"]["start"]), offset(c["range"]["end"])
        data = data[:b] + c["newText"].encode("utf-8") + data[e:]
    open(path, "wb").write(data)
for old, new in renames:
    import os
    os.rename(root + old.replace("@URI@", ""), root + new.replace("@URI@", ""))
