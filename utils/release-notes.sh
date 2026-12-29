#!/bin/sh
# The summary of a release, docs/releases/<version>.md, which release.yml puts
# above GitHub's list of pull requests (docs/releasing.md).
#
#   utils/release-notes.sh         prints it, or says what is wrong with it
#   utils/release-notes.sh --new   starts it: a skeleton, and in a comment what
#                                  was merged since the last release
set -eu
root=$(dirname "$0")/..
version=$(sh "$root/utils/version.sh")
name=docs/releases/$version.md
notes=$root/$name

case ${1-} in
"")
  [ -f "$notes" ] ||
    { echo "release-notes: no $name (start it with utils/release-notes.sh --new)" >&2; exit 1; }
  grep -q '[^[:space:]]' "$notes" ||
    { echo "release-notes: $name is empty" >&2; exit 1; }
  if grep -n '<!--\|TODO' "$notes" >&2; then
    echo "release-notes: $name is not finished (the lines above)" >&2
    exit 1
  fi
  cat "$notes"
  ;;
--new)
  [ ! -e "$notes" ] || { echo "release-notes: $name is there already" >&2; exit 1; }
  last=$(git -C "$root" describe --tags --abbrev=0 --match 'v[0-9]*' --exclude "v$version" HEAD)
  mkdir -p "$root/docs/releases"
  {
    echo "TODO: one sentence: what this release is about."
    echo
    echo "## Reasons to upgrade"
    echo
    echo "- TODO: fixes of crashes, of security problems and of wrong results, with (#PR)"
    echo
    echo "## New"
    echo
    echo "- TODO: what a user can do now; try each with the package of the rehearsal"
    echo
    echo "## Changes to know about"
    echo
    echo "- TODO: what behaves differently, or stops compiling; without any, no section"
    echo
    echo "<!-- Merged since $last; delete this comment when done."
    git -C "$root" log --first-parent --merges --format='%s: %b' "$last..HEAD" |
      sed -n 's/^Merge pull request \(#[0-9]*\) from [^:]*: /\1 /p'
    echo "-->"
  } > "$notes"
  echo "$name"
  ;;
*)
  echo "usage: utils/release-notes.sh [--new]" >&2
  exit 2
  ;;
esac
