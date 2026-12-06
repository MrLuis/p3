# p3-lsp, the p3 language server

`p3-lsp` speaks the [Language Server Protocol](https://microsoft.github.io/language-server-protocol/)
on standard input and output. It is built with p3 (`bin/p3-lsp`). What it does
today (milestone M1 of `localdocs/lsp-plan.md`): **diagnostics as you type**, the
same messages and positions as `p3 --check`, over the editor's unsaved text.

- Every open `.pas` / `.pp` file is checked as a root (a program, or a unit with
  the units it uses); a diagnostic in another file (a unit, an include, `p3.json`)
  goes to that file.
- The settings come from the `p3.json` above the file (mode, `unitPaths`,
  defines, warnings). Without one the mode is `objfpc`: `--default-mode=` or the
  `defaultMode` initialization option say otherwise.
- It never runs anything from the workspace: no generators, no compiletime
  functions (their constants stay unevaluated, as in `--emit-ast`).
- Options: `--debounce-ms=N` (150: the quiet time before analysing after an
  edit), `--default-mode=iso|tp|objfpc`. Positions are UTF-8 if the client offers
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
