#!/bin/sh
# Builds and runs arenabench.
#
#   bench/arena/run.sh [RUNS]
#   P3=<compiler> to use another p3 (default: build/bin/p3)
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
p3=${P3:-$root/build/bin/p3}
runs=${1:-5}
out=$(mktemp -d)
"$p3" --no-project --mode=objfpc -O2 "$here/arenabench.pas" -o "$out/arenabench"
i=1
while [ "$i" -le "$runs" ]; do
  echo "== run $i"; "$out/arenabench"
  i=$((i + 1))
done
rm -rf "$out"
