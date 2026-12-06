#!/bin/sh
# Smoke test of an unpacked package, for a system without LLVM:
#
#   utils/package-smoke.sh <package dir> <p3 source tree>
#
# The source tree gives only the test programs. Without a C compiler it
# checks what works then (--version, -c, and the message when linking);
# with one, it builds and runs programs.
set -eu

if [ $# -ne 2 ]; then
  echo "usage: $0 <package dir> <p3 source tree>" >&2
  exit 2
fi
p3=$(cd "$1" && pwd)/bin/p3
tests=$(cd "$2" && pwd)/tests
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

fail() {
  echo "package-smoke: FAIL: $*" >&2
  exit 1
}

# macOS has no timeout(1).
limit() {
  if command -v timeout >/dev/null; then
    timeout 60 "$@"
  else
    "$@"
  fi
}

# Nothing may point p3 anywhere but into its own package.
unset P3_UNIT_DIR P3_RUNTIME_LIB P3_RUNTIME_IR P3_CC  # (not P3_CROSS_CC)

if ls -d /usr/lib/llvm* /usr/lib/*/libLLVM* >/dev/null 2>&1; then
  echo "package-smoke: note: this system has LLVM installed"
fi
"$p3" --version

# The language server answers, and finds the units of its package: a program
# with a mistake gets its diagnostic.
lsp=$(dirname "$p3")/p3-lsp
[ -x "$lsp" ] || fail "no bin/p3-lsp"
lsp_message() { printf 'Content-Length: %s\r\n\r\n%s' "${#1}" "$1"; }
{
  lsp_message '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}'
  lsp_message '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///package-smoke/t.pas","languageId":"pascal","version":1,"text":"program t;\nuses sysutils;\nbegin\n  x := 1;\nend.\n"}}}'
  sleep 2
  lsp_message '{"jsonrpc":"2.0","id":2,"method":"shutdown"}'
  lsp_message '{"jsonrpc":"2.0","method":"exit"}'
} | limit "$lsp" --debounce-ms=20 > lsp.out || fail "p3-lsp did not exit cleanly"
grep -q '"name":"p3-lsp"' lsp.out || fail "p3-lsp's answer to initialize"
grep -q "undeclared identifier 'x'" lsp.out || {
  cat lsp.out >&2
  fail "p3-lsp's diagnostic for an undeclared name"
}

if ! command -v cc >/dev/null && ! command -v gcc >/dev/null &&
   ! command -v clang >/dev/null; then
  "$p3" -c "$tests/driver/Inputs/hello.pas" -o hello.o || fail "-c"
  [ -s hello.o ] || fail "-c wrote no object"
  if "$p3" "$tests/driver/Inputs/hello.pas" -o hello 2>link.err; then
    fail "linked without a C compiler"
  fi
  grep -q 'cannot find a C compiler to link with' link.err || {
    cat link.err >&2
    fail "unexpected message without a C compiler"
  }
  echo "package-smoke: PASS (without a C compiler: --version, -c, the link message)"
  exit 0
fi

"$p3" "$tests/driver/Inputs/hello.pas" -o hello || fail "building hello"
[ "$(./hello)" = 'Hello, World!' ] || fail "hello's output"

# Library units: compiled with the program and linked from their packaged
# objects, with and without optimization and debug information.
for opts in -O0 -O2 -g '-O2 -fseparate-units'; do
  # $opts is split into its options.
  "$p3" --mode=objfpc $opts "$tests/driver/Inputs/install-units.pas" -o units ||
    fail "building with units ($opts)"
  [ "$(./units)" = 'INSTALLED moved' ] || fail "the units program's output ($opts)"
done

# Tasks (per-architecture assembly) and the network units (epoll or kqueue,
# loopback).
for program in async netasync-echo; do
  for opt in -O0 -O2; do
    "$p3" --mode=objfpc $opt "$tests/run/$program.pas" -o "$program" ||
      fail "building $program $opt"
    limit "./$program" > "$program.out" || fail "running $program $opt"
    diff "$program.out" "$tests/run/$program.expected" ||
      fail "$program's output ($opt)"
  done
done

# Windows programs, when MinGW-w64 is installed (or P3_CROSS_CC names it):
# the package's Windows runtime, and the library units compiled for Windows.
if [ -n "${P3_CROSS_CC:-}" ] || command -v x86_64-w64-mingw32-gcc >/dev/null; then
  for opt in -O0 -O2; do
    "$p3" --mode=objfpc $opt --target=x86_64-w64-mingw32 \
      "$tests/driver/Inputs/install-units.pas" -o units.exe ||
      fail "building units.exe ($opt)"
    [ "$(head -c 2 units.exe)" = MZ ] || fail "units.exe is not a Windows program"
    if command -v wine >/dev/null; then
      [ "$(wine units.exe | tr -d '\r')" = 'INSTALLED moved' ] ||
        fail "units.exe's output under Wine ($opt)"
    fi
  done
  "$p3" --mode=objfpc -O2 --target=x86_64-w64-mingw32 \
    "$tests/run/netasync-echo.pas" -o echo.exe || fail "building echo.exe"
  echo "package-smoke: Windows programs built"
fi

echo "package-smoke: PASS"
