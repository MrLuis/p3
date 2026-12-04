#!/usr/bin/env python3
"""bench/strings/strbench.pas with the unit library of a commit and with the
working tree's, both built for the generic CPU (no -mcpu), run alternately
several times; the best time of each routine, and the ratio.

  compare.py [P3] [BASE] [SECONDS] [RUNS]

P3 defaults to build/bin/p3, BASE to origin/main, SECONDS to 0.3, RUNS to 7.
(run.sh does the same once; this takes the best of several runs, which is
steadier on a machine that is doing other things.)
"""
import re, subprocess, sys, tempfile, pathlib

root = pathlib.Path(__file__).resolve().parents[2]
p3 = sys.argv[1] if len(sys.argv) > 1 else str(root / "build/bin/p3")
base = sys.argv[2] if len(sys.argv) > 2 else "origin/main"
secs = sys.argv[3] if len(sys.argv) > 3 else "0.3"
runs = int(sys.argv[4]) if len(sys.argv) > 4 else 7
work = pathlib.Path(tempfile.mkdtemp())
(work / "base").mkdir()
for u in ["cpu", "sysutils", "strutils", "classes", "nethttp", "netloop", "json"]:
    r = subprocess.run(["git", "-c", "safe.directory=*", "-C", str(root), "show", f"{base}:rtl/{u}.pas"],
                       capture_output=True)
    if r.returncode != 0:
        if u in ("sysutils", "strutils", "cpu"):
            sys.exit(f"cannot read rtl/{u}.pas of {base}: {r.stderr.decode()}")
        continue
    (work / "base" / f"{u}.pas").write_bytes(r.stdout)
bench = str(root / "bench/strings/strbench.pas")
cmd = [p3, "--no-project", "--mode=objfpc", "-O2"]
subprocess.check_call(cmd + ["-I", str(work / "base"), bench, "-o", str(work / "old")])
# both from source (-I), or one would be compiled whole-program (inlined)
# and the other linked from the prebuilt unit library
(work / "newsrc").mkdir()
for f in (root / "rtl").glob("*.pas"):
    (work / "newsrc" / f.name).write_bytes(f.read_bytes())
subprocess.check_call(cmd + ["-I", str(work / "newsrc"), bench, "-o", str(work / "new")])
import hashlib
for name in ("old", "new"):
    data = (work / name).read_bytes()
    dis = subprocess.run(["objdump", "-d", str(work / name)], capture_output=True,
                         text=True).stdout
    print("%s: %d bytes, sha256 %s, %d instructions use ymm" %
          (name, len(data), hashlib.sha256(data).hexdigest()[:12],
           sum(1 for l in dis.splitlines() if "%ymm" in l)))
print("base units:", sorted(p.name for p in (work / "base").iterdir()))
line = re.compile(r"^\s+(.*?)\s+([0-9.]+) ns$")
best, order = {}, []
for _ in range(runs):
    for name in ("old", "new"):
        out = subprocess.run([str(work / name), secs], capture_output=True,
                             text=True, check=True).stdout
        for l in out.splitlines():
            m = line.match(l)
            if m:
                if m.group(1) not in order:
                    order.append(m.group(1))
                k = (m.group(1), name)
                v = float(m.group(2))
                best[k] = min(best.get(k, v), v)
cpu = ""
try:
    cpu = [l for l in open("/proc/cpuinfo") if l.startswith("model name")][0].split(":")[1].strip()
except Exception:
    pass
print("cpu:", cpu, "| best of", runs, "runs,", secs, "s each, ns per call;",
      "old =", base, "new = working tree")
print("%-34s %12s %12s %8s" % ("routine", "old", "new", "old/new"))
for rt in order:
    o, n = best[(rt, "old")], best[(rt, "new")]
    print("%-34s %12.1f %12.1f %7.2fx" % (rt, o, n, o / n))
