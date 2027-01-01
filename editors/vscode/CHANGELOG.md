# Changelog

The extension's version is its own, independent of the compiler's.

## 0.1.6

- `p3.json` schema: `params`, `benches`, `reportUnsafe`, `verify`, and the
  checks `assertions`, `contracts` and `memtracking`.

## 0.1.5

- `p3.json` schema: `formatVersion`, and `incremental`.
- Highlighting for `borrowed`, `scope` and `moveonly`.

## 0.1.4

- New extension icon: the El Coquí frog head, which stays readable at small
  sizes.

## 0.1.3

- README: other Pascal extensions, such as OmniPascal, can report false
  errors in p3 projects.

## 0.1.2

- Fix: the language server did not start in 0.1.0 and 0.1.1, because the
  package left out the library its client needs.
- Debugger formatters for short strings (`string` without `{$H+}`, and
  `string[N]`), for programs built by a p3 newer than 0.1.2-rc.2.

## 0.1.1

- README: CodeLLDB is the recommended debugger; how to turn on the language
  server, with the paths to set on macOS.

## 0.1.0

- Syntax highlighting, snippets and the `p3.json` schema.
- Build, check and run tasks, the `$p3` problem matcher, check on save.
- Formatting with `p3 fmt`.
- Safety report (unsafe and unchecked regions).
- Test Explorer for `[Test]` procedures (`p3 test`).
- Debugging (`"type": "p3"`) through CodeLLDB, the C/C++ extension or
  `lldb-dap`, with pretty-printers for `string`, `array of T` and `TSpan<T>`.
- LLVM IR and assembly preview.
- Language server (`p3-lsp`), off by default: live diagnostics.
- `P3: New Project`.
