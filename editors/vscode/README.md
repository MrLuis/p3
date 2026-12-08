# P3 Pascal for VS Code

Language support for the [P3 Pascal compiler](https://github.com/MrLuis/p3):
highlighting, project tasks, tests, debugging and, optionally, a language
server.

## Requirements

The extension drives the compiler, which it does not include: install `p3`
(and `p3-lsp`, for the language server) from the
[releases](https://github.com/MrLuis/p3/releases) or the package managers
listed in the compiler's README, and have it on the `PATH` or set `p3.path`.

**For debugging, install
[CodeLLDB](https://marketplace.visualstudio.com/items?itemName=vadimcn.vscode-lldb)
(recommended).** It includes its own debugger, so there is nothing else to set
up. The C/C++ extension (with GDB) and LLDB DAP also work, but need a debugger
installed separately.

## Turning on the language server

The language server is off by default. To turn it on, add to your settings:

```json
{
  "p3.lsp.enabled": true
}
```

If the programs are not found, give their full paths: `p3.path` is the
compiler (`p3`) and `p3.lsp.path` the language server (`p3-lsp`). On macOS,
VS Code started from the Dock may not see your shell's `PATH`; with Homebrew
on Apple silicon:

```json
{
  "p3.lsp.enabled": true,
  "p3.path": "/opt/homebrew/bin/p3",
  "p3.lsp.path": "/opt/homebrew/bin/p3-lsp"
}
```

Then run *Developer: Reload Window*.

## Other Pascal extensions

Extensions such as OmniPascal also handle `.pas` files, and may report errors
of their own, such as `Cannot find unit SysUtils`, in programs p3 compiles.
Disable them for your p3 projects: in the Extensions view, click the gear and
choose *Disable (Workspace)*.

## Features

- **Syntax highlighting** for P3 Pascal, including backtick strings with
  `${expr}` interpolation, `async`/`await`, `iterator`/`yield`, `owned`,
  `autofree`, `defer`, `unsafe`, attributes and compiler directives. `.p3i`
  files are always P3; `.pas`, `.pp` and `.inc` files are treated as P3 inside a
  folder tree with a `p3.json` (setting `p3.pascalFiles`).
- **`p3.json` schema**: completion, hover text and validation of project files,
  tasks included.
- **Test Explorer**: the units' `[Test]` procedures (`p3 test`, see the
  compiler's README) are listed under the project's `"tests"`; run all, a unit
  or one test, with the failure message at the test.
- **Build, check and run** tasks for every `p3.json` in the workspace (with
  debug and release profiles and the project's own `tasks`), and the `$p3`
  problem matcher, so errors land in the Problems panel.
- **Check on save**: runs `p3 --check` for the saved file (`p3.checkOnSave`).
- **Formatting**: *Format Document* (and format on save, with `editor.formatOnSave`) runs `p3 fmt` on the buffer; the tab size sets the indentation. P3 is the default formatter of P3 files.
- **Safety report**: the same check asks the compiler for `--verbose=json`; the status bar shows how many `unsafe` and `unchecked` regions the files checked have, the lines are highlighted (orange: unsafe, yellow: unchecked, green: checked), and *P3: Show Safety Report* lists them to jump to (`p3.safetyReport`).
- **Debugging** (`"type": "p3"`): builds with `-g -O0`, then launches your
  debugger with pretty-printers for `string`, `array of T` and `TSpan<T>` and
  breakpoints on runtime errors (`stopOnRuntimeErrors`) and, optionally, raised
  exceptions (`stopOnPascalExceptions`). It uses
  [CodeLLDB](https://marketplace.visualstudio.com/items?itemName=vadimcn.vscode-lldb)
  if installed, else the C/C++ extension with GDB, else `lldb-dap`
  (`backend` in the launch configuration picks one).
- **Inspect LLVM IR / Assembly** side by side with the source
  (`P3: Inspect LLVM IR`, `P3: Inspect Assembly`; `p3.inspect.optimize`).
- **`P3: New Project`**, which runs `p3 init`.
- Snippets for the usual constructs.

## Language server (experimental)

`p3-lsp` (built next to `p3`) gives diagnostics as you type, from the same
analysis as `p3 --check` over your unsaved text. Turn it on with
`"p3.lsp.enabled": true` (and `p3.lsp.path` if it is not on the PATH). The
check on save is then off. It never runs generators or compiletime functions.
Without a `p3.json`, files are read as `objfpc` (`p3.lsp.defaultMode`).

## Settings

| Setting | Default | |
|---|---|---|
| `p3.path` | `p3` | The compiler executable |
| `p3.checkOnSave` | `true` | `p3 --check` on save |
| `p3.safetyReport` | `true` | status bar, highlights and list of the unsafe / unchecked regions, from the check on save |
| `p3.inspect.optimize` | `2` | `-O` level of the IR / assembly previews |
| `p3.lsp.enabled` | `false` | Use `p3-lsp` for live diagnostics |
| `p3.lsp.path` | `p3-lsp` | The language server executable |
| `p3.lsp.defaultMode` | `objfpc` | Mode of files outside a project |
| `p3.pascalFiles` | `true` | P3 language for `.pas`/`.pp`/`.inc` in projects |

## Debugging

```json
{ "type": "p3", "request": "launch", "name": "Debug P3 project",
  "cwd": "${workspaceFolder}", "stopOnRuntimeErrors": true }
```

`program` defaults to the `output` of the project's `p3.json`. On Windows the
launch configuration builds DWARF, which CodeLLDB and the GDB of the C/C++
extension read (the Microsoft `cppvsdbg` debugger reads PDB only). On macOS,
source-level debugging needs `dsymutil` on the executable (a compiler item
still open).

### Visual Studio, WinDbg and `cppvsdbg` (Windows)

These read the `.pdb` of CodeView debug information: build with
`"debugFormat": "codeview"` in `p3.json` (or `p3 --debug-format=codeview`),
which writes `<program>.pdb` next to the executable. `debug/p3.natvis` shows
strings and dynamic arrays (`ansistring`, `array of T`) in them; this is not
wired into the `"type": "p3"` launch configuration yet, so use the debugger's
own configuration:

```json
{ "type": "cppvsdbg", "request": "launch", "name": "Debug P3 (CodeView)",
  "program": "${workspaceFolder}/bin/app.exe", "cwd": "${workspaceFolder}",
  "visualizerFile": "${extensionInstallFolder:MrLuis.p3-lang}/debug/p3.natvis" }
```

In WinDbg: `.nvload <path>\p3.natvis`. The visualizers have not been tried in a
debugger yet.

## Development

```
node test/run.js          # tests (no VS Code needed)
npm run package           # p3-lang-<version>.vsix (via @vscode/vsce)
code --install-extension p3-lang-<version>.vsix
```

The extension has its own version (`version` in `package.json`, listed in
`CHANGELOG.md`), independent of the compiler's. Publishing is the
`vscode-publish` workflow, run by a tag `p3-lang-v<version>` (see
`docs/vscode-publishing.md`).
