"""Runs p3proto on each case of errors.txt and compares what it says.

  errors.py P3PROTO CASES DIR

A case is the text of t.proto up to the line that starts with ">>> ", which is
the message without the name of the file. "// is NAME" starts another file, for
t.proto to import. Prints what is different, and how many cases there are.
"""
import concurrent.futures
import os
import subprocess
import sys

tool, cases, out = sys.argv[1:]


def run(case):
    number, line, text, want = case
    where = os.path.join(out, str(number))
    files = {"t.proto": []}
    name = "t.proto"
    for l in text:
        if l.startswith("// is "):
            name = l[6:].strip()
            files[name] = []
        else:
            files[name].append(l)
    for name, lines in files.items():
        path = os.path.join(where, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", newline="\n", encoding="utf-8") as f:
            f.write("".join(lines))
    r = subprocess.run([tool, "-I", where, "--out=" + where, "t.proto"],
                       capture_output=True, text=True, encoding="utf-8")
    got = r.stdout.strip()
    for prefix in (where + "/t.proto:", where + "/"):
        got = got.replace(prefix, "")
    wrong = []
    if got != want:
        wrong.append("got:  " + got)
        wrong.append("want: " + want)
    if r.returncode != 1 or r.stderr:
        wrong.append("exit code %d %s" % (r.returncode, r.stderr))
    if [f for f in os.listdir(where) if f.endswith(".pas")]:
        wrong.append("a unit was written")
    return "".join("%s:%d: %s\n" % (cases, line, w) for w in wrong)


todo, text = [], []
with open(cases, encoding="utf-8") as f:
    for number, l in enumerate(f, 1):
        if l.startswith(">>> "):
            todo.append((len(todo), number, text, l[4:].strip()))
            text = []
        elif not l.startswith("#"):
            text.append(l)
with concurrent.futures.ThreadPoolExecutor(4) as pool:
    results = list(pool.map(run, todo))
sys.stdout.write("".join(results))
print("%d cases, %d wrong" % (len(todo), sum(1 for r in results if r)))
sys.exit(any(results))
