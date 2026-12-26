#!/bin/sh
# Prints p3's version as CMakeLists.txt has it, the suffix included
# (0.2.0-rc.1): what p3 --version says, and a release's tag without its v.
set -eu
cmake=$(dirname "$0")/../CMakeLists.txt
number=$(sed -n 's/^project(p3 VERSION \([0-9.]*\) .*/\1/p' "$cmake")
[ -n "$number" ] || { echo "version: no version in $cmake" >&2; exit 1; }
grep -q '^set(P3_VERSION_SUFFIX "[^"]*")' "$cmake" ||
  { echo "version: no P3_VERSION_SUFFIX in $cmake" >&2; exit 1; }
echo "$number$(sed -n 's/^set(P3_VERSION_SUFFIX "\([^"]*\)").*/\1/p' "$cmake")"
