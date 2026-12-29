"""race.py DIR ROUNDS COMPILER...: in DIR, four compiles at once that share gen/,
two of them with -dBIG, then one of each alone. Every program must be the one
its own options ask for, and nothing half made may stay in gen/."""
import os
import shutil
import subprocess
import sys

directory, rounds, compiler = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
os.chdir(directory)
WANT = {False: '{"X":0} 720', True: '{"X":0,"Y":0,"Z":0,"Name":""} 1440'}
bad = 0


def command(name, big):
    return compiler + ["--mode=objfpc", "--generator=json"] + \
        (["-dBIG"] if big else []) + ["main.pas", "-o", name]


def check(what, name, big, status, output):
    global bad
    if status == 0:
        run = subprocess.run([os.path.abspath(name)], stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, universal_newlines=True)
        output = run.stdout.strip()
        if output == WANT[big]:
            return
    bad += 1
    print("%s, big=%s, status %s: %s" % (what, big, status, output[:500]))


for n in range(rounds):
    shutil.rmtree("gen", ignore_errors=True)
    jobs = []
    for i in range(4):
        name, big = "out%d.exe" % i, i % 2 == 1
        jobs.append((name, big, subprocess.Popen(
            command(name, big), stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, universal_newlines=True)))
    for name, big, job in jobs:
        output = job.communicate()[0]
        check("round %d, together" % n, name, big, job.returncode, output)
    for big in (False, True):
        alone = subprocess.run(command("alone.exe", big), stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, universal_newlines=True)
        check("round %d, alone after" % n, "alone.exe", big, alone.returncode,
              alone.stdout)
for where, dirs, files in os.walk("gen"):
    for name in dirs + files:
        if "tmp" in name:
            bad += 1
            print("left behind: " + os.path.join(where, name))
print("failures: %d" % bad)
