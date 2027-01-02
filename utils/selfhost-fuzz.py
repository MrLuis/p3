#!/usr/bin/env python3
"""Differential fuzzing of the two compilers: gives the C++ p3 and the
self-hosted one the same mutated programs and reports

  crash   a compiler stops by a signal or an unexpected exit status, or
          reports a sanitizer error or an internal compiler error
  hang    a compiler does not finish in time, also when it runs alone
  diag    the exit status or the diagnostics differ
  output  both accept the program and write different IR

Usage:
  utils/selfhost-fuzz.py --ref build/bin/p3 --new build/bin/p3-self-asan \\
      [--count=2000] [--seed=1] [--jobs=N] [--out=DIR] [--max-repeat=N]
      [--timeout=60] [--alone-timeout=300] [PATH...]

The programs to mutate are the .pas files under the PATHs (default: tests,
selfhost, examples, bench, rtl). Mutant number I of seed S is always the same
for the same files. With --corpus, the PATHs' files, of any name, are run as
they are, e.g. a corpus of p3-fuzz (tools/fuzz/p3-fuzz.cpp).

An input that takes a compiler more than --timeout seconds, while --jobs of
them run, is compiled again at the end, by itself, with --alone-timeout. Its
times are printed, and all the checks are made on that second run: only a
compiler that passes this limit too is a hang.

Each kind of failure is reported once per message, with its input saved in
--out. Exit status 1 if there was any.

Compiling can run code: compiletime routines and source generators. Seeds
that use either are left out, so that no mutated code is ever run.
"""
import argparse, concurrent.futures, os, random, re, shutil, subprocess, sys
import tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODES = ("iso", "tp", "objfpc")
WHO = ("C++", "self-hosted")
RUNS_CODE = re.compile(rb"compiletime|generator", re.I)
# A compiler's own failure, in forms that a quoted source line cannot take.
BROKEN = re.compile(rb"^(?:==\d+==\s*ERROR: \w+Sanitizer: |"
                    rb"\S+\.c:\d+:\d+: runtime error: |LLVM ERROR: |"
                    rb"\S+: (?:fatal )?error: internal compiler error: )", re.M)
TOKEN = re.compile(rb"""\{[^}]*\}|\(\*.*?\*\)|//[^\n]*|'(?:[^'\n]|'')*'|`[^`]*`"""
                   rb"""|[A-Za-z_]\w*|\$[0-9A-Fa-f]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?"""
                   rb"""|:=|<=|>=|<>|\.\.|\*\*|=>|\?\.|\?\?|\+=|-=|\s+|.""", re.S)
WORDS = [w.encode() for w in """
and array as asm begin break case class const constref constructor continue
destructor dispose div do downto else end except exit false file finalization
finally for forward function generic goto if implementation in inherited
initialization inline interface is label mod new nil not object of on operator
or out overload override packed pointer private procedure program property
protected public published raise record reintroduce repeat result self set shl
shr specialize static string strict then threadvar to true try type unit until
uses var virtual while with xor yield async await owned span unsafe
integer longint int64 qword byte word char boolean real double shortstring
ansistring text sizeof length setlength high low ord chr succ pred inc dec
writeln readln assigned copy concat pos insert delete abs sqr trunc round
""".split()]
PUNCT = [b";", b":", b",", b".", b"..", b":=", b"=", b"<>", b"<", b">", b"<=",
         b">=", b"+", b"-", b"*", b"/", b"(", b")", b"[", b"]", b"^", b"@",
         b"=>", b"?", b"?.", b"??", b"+=", b"'", b"{", b"}", b"(*", b"*)",
         b"`", b"#", b"$", b"&", b"|", b"!", b"\0", b"\n", b"\r", b"\xff"]
LITERALS = [b"0", b"1", b"-1", b"127", b"128", b"255", b"256", b"32767",
            b"32768", b"65536", b"2147483647", b"2147483648", b"4294967296",
            b"9223372036854775807", b"9223372036854775808",
            b"18446744073709551615", b"18446744073709551616",
            b"99999999999999999999999999", b"$7FFFFFFFFFFFFFFF",
            b"$FFFFFFFFFFFFFFFF", b"1e308", b"1e309", b"1e-400", b"0.0", b"''",
            b"'a'", b"'" + b"x" * 255 + b"'", b"'" + b"x" * 300 + b"'",
            b"#0", b"#255", b"#65536"]
DIRECTIVES = [b"{$mode objfpc}", b"{$mode tp}", b"{$H+}", b"{$H-}", b"{$R+}",
              b"{$R-}", b"{$Q+}", b"{$B+}", b"{$T+}", b"{$X-}", b"{$P+}",
              b"{$ifdef p3}", b"{$ifndef x}", b"{$else}", b"{$endif}",
              b"{$if sizeof(integer) > 2}", b"{$ifend}", b"{$define x}",
              b"{$undef x}", b"{$I x.inc}", b"{$minenumsize 4}",
              b"{$packrecords 1}", b"{$align 8}", b"{$scopedenums on}"]


def pas_files(paths, any_name):
    for p in paths:
        if os.path.isdir(p):
            for root, dirs, files in os.walk(p):
                dirs.sort()
                for f in sorted(files):
                    if any_name or f.endswith(".pas"):
                        yield os.path.join(root, f)
        else:
            yield p


def span(rng, toks, longest=12):
    i = rng.randrange(len(toks))
    return i, min(len(toks), i + rng.randint(1, longest))


def mutate(rng, data, other, repeat):
    toks = TOKEN.findall(data) or [b" "]
    for _ in range(rng.choice((1, 1, 1, 2, 2, 3, 5))):
        if not toks:
            toks = [b" "]
        kind = rng.randrange(11)
        i, j = span(rng, toks)
        if kind == 0:
            del toks[i:j]
        elif kind == 1:
            toks[j:j] = toks[i:j]
        elif kind == 2:
            k = rng.randrange(len(toks))
            toks[i], toks[k] = toks[k], toks[i]
        elif kind == 3:  # a piece of another program
            donor = TOKEN.findall(other) or [b" "]
            a, b = span(rng, donor, 40)
            toks[i:rng.choice((i, j))] = donor[a:b]
        elif kind == 4:  # one word, number or sign for another of its kind
            for k in range(i, len(toks)):
                if toks[k][:1].isalpha():
                    toks[k] = rng.choice(WORDS + [t for t in toks[:200]
                                                  if t[:1].isalpha()])
                    break
                if toks[k][:1].isdigit() or toks[k][:1] in (b"'", b"$"):
                    toks[k] = rng.choice(LITERALS)
                    break
                if not toks[k].isspace():
                    toks[k] = rng.choice(PUNCT)
                    break
        elif kind == 5:
            toks.insert(i, b" " + rng.choice(WORDS) + b" ")
        elif kind == 6:
            toks.insert(i, rng.choice(PUNCT))
        elif kind == 7:
            toks.insert(i, rng.choice(DIRECTIVES))
        elif kind == 8:  # deep nesting
            toks.insert(i, rng.choice((b"(", b"begin ", b"[", b"^", b"not ",
                                       b"array of ", b"if x then ", b"-"))
                        * min(repeat, rng.choice((10, 100, 600, 5000))))
        elif kind == 9:  # raw bytes
            toks[i] = bytes(rng.randrange(256) for _ in range(rng.randint(1, 4)))
        else:  # cut short
            del toks[max(i, 1):]
    return b"".join(toks)


class Fuzzer:
    def __init__(self, args, files):
        self.args = args
        self.files = files

    def make(self, index, tmp):
        """Input number index: (path, mode, its seed file, options)."""
        if self.args.corpus:
            src = self.files[index]
            with open(src, "rb") as f:
                data = f.read()
            if RUNS_CODE.search(data):
                return None
            # as p3-fuzz picks the dialect, from the first byte
            mode = "iso"
            if data and data[0] & 1:
                mode = "objfpc" if data[0] & 2 else "tp"
        else:
            rng = random.Random("%d:%d" % (self.args.seed, index))
            src, seed_data = rng.choice(self.files)
            data = mutate(rng, seed_data, rng.choice(self.files)[1],
                          self.args.max_repeat)
            if RUNS_CODE.search(data):
                return None
            own = "objfpc" if re.search(rb"(?i)\{\$mode objfpc|\bclass\b",
                                        seed_data) else "tp"
            mode = rng.choice((own, own, own, rng.choice(MODES)))
        path = os.path.join(tmp, "m%d.pas" % index)
        with open(path, "wb") as f:
            f.write(data)
        # mostly the front end and code generation; now and then the
        # optimizer and the back end too
        how = [["--emit-llvm"], ["--emit-llvm", "-g"], ["-c", "-O2"]][
            (0, 0, 0, 0, 0, 0, 1, 1, 2, 2)[index % 10]]
        return path, mode, src, how

    def compile(self, compiler, path, mode, src, how, tmp, timeout):
        """(exit status or "timeout", output, errors, command, seconds)"""
        cmd = [compiler, *how, "--no-project", "--mode=" + mode,
               "-fdiagnostics-color=never", "-I", os.path.dirname(src),
               "-I", os.path.join(os.path.dirname(src), "lib"),
               # (the same path for both, as messages may name it)
               "-o", "-" if how[0] == "--emit-llvm" else
               os.path.join(tmp, "out.o"), path]
        env = dict(os.environ, ASAN_OPTIONS="detect_leaks=0")
        start = time.monotonic()
        try:
            r = subprocess.run(cmd, capture_output=True, cwd=tmp, env=env,
                               timeout=timeout)
        except subprocess.TimeoutExpired:
            return "timeout", b"", b"", cmd, timeout
        return r.returncode, r.stdout, r.stderr, cmd, time.monotonic() - start

    @staticmethod
    def crash_of(status, err):
        """What shows that a compiler broke, or None."""
        # (a sanitizer exits with status 1, as for any compile error, so
        # its report is what counts)
        m = BROKEN.search(err)
        if m:
            return err[m.start():].split(b"\n")[0].decode("latin-1")
        if status not in (0, 1):
            lines = err.strip().split(b"\n")
            return "exit status %s: %s" % (status,
                                           lines[-1][:200].decode("latin-1"))
        return None

    def check_alone(self, index):
        """check() again, for an input that passed the usual limit. Nothing
        else may be running."""
        return self.check(index, self.args.alone_timeout)

    def check(self, index, alone=None):
        """The failures of input number index: [(kind, key, report, data)].
        alone: the limit in seconds, when it is the only one running."""
        with tempfile.TemporaryDirectory() as tmp:
            made = self.make(index, tmp)
            if made is None:
                return None
            path, mode, src, how = made
            results = []
            for c in (self.args.ref, self.args.new):
                results.append(self.compile(c, path, mode, src, how, tmp,
                                            alone or self.args.timeout))
                # (a unit compiled with -c leaves its object and its .p3i:
                # the second compiler would take them as up to date and
                # skip the unit, and with it its warnings; a unit with a
                # compiletime constant leaves a directory, gen)
                for entry in list(os.scandir(tmp)):
                    if entry.path == path:
                        continue
                    if entry.is_dir(follow_symlinks=False):
                        shutil.rmtree(entry.path)
                    else:
                        os.remove(entry.path)
            with open(path, "rb") as f:
                data = f.read()
        found = []
        if alone:
            print("slow: input %d, from %s: over %g s beside others; alone: %s"
                  % (index, os.path.relpath(src, ROOT), self.args.timeout,
                     ", ".join("%s %s" % (who, "over %g s" % r[4]
                                          if r[0] == "timeout" else
                                          "%.1f s" % r[4])
                               for who, r in zip(WHO, results))), flush=True)

        def report(kind, key, text):
            head = "%s\ninput %d (seed %d), from %s\n" % (
                text, index, self.args.seed, os.path.relpath(src, ROOT))
            head += "".join("  %s\n" % " ".join(r[3]) for r in results)
            # the same message with other names or places is the same failure
            key = re.sub(r"0x[0-9a-f]+|\d+|'[^']*'|\S*m\d+\.pas\S*", "_", key)
            found.append((kind, key, head, data))

        for who, (status, _, err, _, _) in zip(WHO, results):
            if status == "timeout":
                report("hang", who, "hang: the %s compiler" % who)
            else:
                broke = self.crash_of(status, err)
                if broke:
                    report("crash", who + broke,
                           "crash: the %s compiler: %s\n%s" % (
                               who, broke, err[-3000:].decode("latin-1")))
        if found:
            return found
        ref, new = results
        if ref[0] != new[0] or ref[2] != new[2]:
            a, b = ref[2].split(b"\n"), new[2].split(b"\n")
            x, y = next(((x, y) for x, y in zip(a + [b""] * len(b),
                                                b + [b""] * len(a)) if x != y),
                        (b"", b""))
            x, y = x[:300].decode("latin-1"), y[:300].decode("latin-1")
            report("diag", "%s|%s" % (x, y),
                   "diag: exit status %s and %s; first different line:\n"
                   "  C++:         %s\n  self-hosted: %s" % (ref[0], new[0], x, y))
        # (above -O0 the two compilers' IR is not byte for byte the same)
        elif ref[1] != new[1]:
            x, y = next(((x, y) for x, y in zip(ref[1].split(b"\n"),
                                                new[1].split(b"\n")) if x != y),
                        (b"(end)", b"(end)"))
            x, y = x[:300].decode("latin-1"), y[:300].decode("latin-1")
            report("output", "%s|%s" % (x, y),
                   "output: first different line:\n"
                   "  C++:         %s\n  self-hosted: %s" % (x, y))
        return found


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--ref", required=True, help="the C++ p3")
    ap.add_argument("--new", required=True, help="the self-hosted compiler")
    ap.add_argument("--count", type=int, default=2000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    ap.add_argument("--timeout", type=int, default=60, help="seconds")
    ap.add_argument("--alone-timeout", type=int, default=300,
                    help="seconds for an input that passed --timeout, when it "
                         "is compiled again by itself")
    ap.add_argument("--out", default="selfhost-fuzz-failures")
    ap.add_argument("--max-repeat", type=int, default=5000,
                    help="the longest run of one repeated token, as in deep "
                         "nesting")
    ap.add_argument("--corpus", action="store_true")
    ap.add_argument("paths", nargs="*")
    args = ap.parse_args()
    args.ref, args.new = os.path.abspath(args.ref), os.path.abspath(args.new)
    paths = [os.path.abspath(p) for p in args.paths] or [
        os.path.join(ROOT, d)
        for d in ("tests", "selfhost", "examples", "bench", "rtl")]
    files = list(pas_files(paths, args.corpus))
    if args.corpus:
        count = len(files)
    else:
        seeds = []
        for f in files:
            with open(f, "rb") as h:
                data = h.read()
            # large sources make slow mutants that find little more
            if len(data) <= 40000 and not RUNS_CODE.search(data):
                seeds.append((f, data))
        files, count = seeds, args.count
    if not files:
        sys.exit("selfhost-fuzz: no programs found")

    fuzzer = Fuzzer(args, files)
    seen, ran, total, late = {}, 0, 0, []

    def record(index, found):
        nonlocal total
        for kind, key, text, data in found:
            total += 1
            if (kind, key) in seen:
                seen[kind, key][1] += 1
                continue
            name = "%s-%d" % (kind, index)
            seen[kind, key] = [name, 1]
            os.makedirs(args.out, exist_ok=True)
            with open(os.path.join(args.out, name + ".pas"), "wb") as f:
                f.write(data)
            with open(os.path.join(args.out, name + ".txt"), "w",
                      encoding="utf-8", errors="replace") as f:
                f.write(text)

    with concurrent.futures.ThreadPoolExecutor(args.jobs) as ex:
        for index, found in enumerate(ex.map(fuzzer.check, range(count))):
            if found is None:
                continue
            ran += 1
            if any(kind == "hang" for kind, *_ in found):
                late.append((index, found))
            else:
                record(index, found)
    for index, found in late:
        # (once a compiler is known to hang, the run has failed: its other
        # inputs are counted without waiting for each of them again)
        if not all((kind, key) in seen for kind, key, *_ in found
                   if kind == "hang"):
            found = fuzzer.check_alone(index)
        record(index, found)
    for (kind, _), (name, times) in seen.items():
        with open(os.path.join(args.out, name + ".txt"), encoding="utf-8") as f:
            lines = f.read().split("\n")
        print("%s (%d times):\n  %s" % (name, times, "\n  ".join(lines[:3])))
    print("%d inputs run, %d failures, %d distinct%s" %
          (ran, total, len(seen),
           " (saved in %s)" % args.out if seen else ""))
    return 1 if seen else 0


if __name__ == "__main__":
    sys.exit(main())
