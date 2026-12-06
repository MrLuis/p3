# p3-lsp, the p3 language server

`p3-lsp` speaks the [Language Server Protocol](https://microsoft.github.io/language-server-protocol/)
on standard input and output. It is built with p3 (`bin/p3-lsp`). What it does
today (milestones M1 and M2 of `localdocs/lsp-plan.md`): **diagnostics as you
type**, the same messages and positions as `p3 --check`, over the editor's
unsaved text; **Go to Definition**, **Hover** (the declaration, and the comment
above it) and the **outline** (Document Symbols), from an index of the checked
program.

- Definition and hover work on every name the checker resolved: variables,
  parameters, fields, methods, properties, types (also in a method's heading),
  enumeration values, units in `uses`, named arguments, and across units.
  Predeclared names (`writeln`, `integer`) have no declaration to go to.
- While a file does not parse, the answers come from the last text that did,
  mapped across the lines the edit left alone; on a changed line there is none.

- Every open `.pas` / `.pp` file is checked as a root (a program, or a unit with
  the units it uses); a diagnostic in another file (a unit, an include, `p3.json`)
  goes to that file.
- The settings come from the `p3.json` above the file (mode, `unitPaths`,
  defines, warnings). Without one the mode is `objfpc`: `--default-mode=` or the
  `defaultMode` initialization option say otherwise.
- It never runs anything from the workspace: no generators, no compiletime
  functions (their constants stay unevaluated, as in `--emit-ast`).
- Options: `--debounce-ms=N` (150: the quiet time before analysing after an
  edit), `--default-mode=iso|tp|objfpc`; `--dump-index FILE [-I DIR]` prints the symbol
  index (for tests). Positions are UTF-8 if the client offers
  them, else UTF-16.

## Editors

VS Code: the extension in `editors/vscode` (`p3.lsp.enabled`).

Neovim (0.11):

```lua
vim.lsp.config('p3', {
  cmd = { 'p3-lsp' },
  filetypes = { 'pascal' },
  root_markers = { 'p3.json', '.git' },
  init_options = { defaultMode = 'objfpc' },
})
vim.lsp.enable('p3')
```

Helix (`languages.toml`):

```toml
[language-server.p3-lsp]
command = "p3-lsp"

[[language]]
name = "pascal"
language-servers = ["p3-lsp"]
roots = ["p3.json"]
```
