# Integrating p3 with editors and tools

How to connect p3 to the tools you write code in. For what the language
server can do, see [lsp.md](lsp.md); for what the VS Code extension adds
(tasks, debugging, the test explorer), see
[editors/vscode/README.md](../editors/vscode/README.md).

## Formatting with p3 fmt

`p3 fmt` reindents and respaces Pascal source and keeps your line breaks,
comments, strings and `{$...}` directives (see
[Formatting source](../README.md#formatting-source-p3-fmt) in the README for
what it does). It needs only the `p3` executable, not the language server.

The command line is the same everywhere:

```sh
p3 fmt src/app.pas            # reformat a file in place
p3 fmt src                    # every Pascal file in a directory, and below it
p3 fmt --check src            # write nothing; list the files that would change
p3 fmt --indent=4 src/app.pas # spaces per level (default 2)
p3 fmt --stdout src/app.pas   # print the result
p3 fmt - < src/app.pas        # read standard input, write standard output
```

`--check` exits with 1 if a file would change, so it fits a hook or CI. A file
whose tokens or comments the formatter cannot reproduce (an unterminated
comment, say) is left alone and reported; nothing half-formatted is written.

### VS Code

The P3 extension (see below) registers `p3 fmt` as the formatter of the `P3`
language, so `Format Document` (`Shift+Alt+F`; `Shift+Option+F` on macOS)
works in any `.pas`, `.pp` or `.inc` file the extension has claimed (files in
a folder with a `p3.json`; the language selector at the bottom right shows
`P3`). It runs the `p3` named by `p3.path`, and takes the indent from the
editor's tab size for that file.

To format on save, and to use two spaces as `p3 fmt` does by default, put this
in `settings.json`:

```json
{
  "[p3]": {
    "editor.formatOnSave": true,
    "editor.tabSize": 2,
    "editor.insertSpaces": true
  }
}
```

Without the extension, any extension that runs a command on save can call
`p3 fmt --stdout -` (text in, text out).

### Other editors

Anything that can pipe the buffer through a command can use `p3 fmt -`.

- **Vim / Neovim:** `:%!p3 fmt -` formats the buffer. For `gq` and `=`:
  `setlocal formatprg=p3\ fmt\ -` and `setlocal equalprg=p3\ fmt\ -` in
  `after/ftplugin/pascal.vim`.
- **Emacs:** `M-x shell-command-on-region` on the whole buffer with
  `p3 fmt -` and a prefix argument (`C-u M-|`) replaces the region by the
  output.
- **Formatters frameworks** (conform.nvim, Format on Save in JetBrains
  *File Watchers*, and the like): a command `p3` with the arguments
  `fmt -`, input on standard input, output on standard output.

### Git and CI

Check the formatting before a commit, with `.git/hooks/pre-commit`:

```sh
#!/bin/sh
p3 fmt --check src tests || { echo "run: p3 fmt src tests"; exit 1; }
```

or in GitHub Actions, after installing p3:

```yaml
- run: p3 fmt --check .
```

`--check` prints the files that would change, one per line, so the log says
which to format.

## Setting up p3-lsp with VS Code

`p3-lsp` is a [Language Server Protocol](https://microsoft.github.io/language-server-protocol/)
server for p3. VS Code reaches it through the **P3 extension**
(`editors/vscode`), which starts the server and sends it your files. In VS
Code you get diagnostics as you type, Go to Definition, Hover, the outline,
completion and signature help, Find References, Rename and Workspace
Symbols.

### What you need

- **p3 and p3-lsp.** The [releases](https://github.com/MrLuis/p3/releases)
  have both, from 0.1.2-rc.2. Or build them as in [build.md](build.md); `p3-lsp`
  is built next to `p3`:

  ```sh
  cmake -G Ninja -S . -B build
  ninja -C build p3 p3-lsp          # build/bin/p3 and build/bin/p3-lsp
  ```

  The server runs the compiler's own analysis, so `p3-lsp` and `p3` should
  come from the same release or build. Put their `bin` directory on your `PATH`
  (or give the full paths in the settings below).
- **VS Code** 1.85 or later.

### 1. Install the extension

Search for **P3 Pascal** in the Extensions view, or run
`code --install-extension MrLuis.p3-lang`. It is on the
[Visual Studio Marketplace](https://marketplace.visualstudio.com/items?itemName=MrLuis.p3-lang)
and on [Open VSX](https://open-vsx.org/extension/MrLuis/p3-lang) (VSCodium,
Cursor and others).

To install it from the source instead (this needs **Node.js** with npm):

```sh
cd editors/vscode
npm run package                          # p3-lang-<version>.vsix
code --install-extension p3-lang-0.1.0.vsix
```

(`npm run package` installs the extension's runtime dependency,
`vscode-languageclient`, and runs `@vscode/vsce`. The version in the file name
is the one in `editors/vscode/package.json`.)

To try the extension without packaging it, run `npm install` in
`editors/vscode`, then start VS Code with
`code --extensionDevelopmentPath=/path/to/p3/editors/vscode /path/to/your/project`.

### 2. Turn the language server on

The server is off by default while it is new. In your settings
(`Ctrl+,`, or `.vscode/settings.json` in your project):

```json
{
  "p3.lsp.enabled": true,
  "p3.lsp.path": "/path/to/p3/build/bin/p3-lsp"
}
```

`p3.lsp.path` can be left out if `p3-lsp` is on the `PATH` that VS Code was
started with. (On macOS, VS Code started from the Dock does not see the
`PATH` of your shell: use the full path.) Reload the window, or run
`Developer: Reload Window`, after changing these.

With the server on, the extension no longer runs `p3 --check` when you save:
the server does the same analysis, live. The `P3` output channel
(`View > Output`) says `p3-lsp started`, and shows what the server writes to
its standard error if it stops.

### 3. Open a project

Open a folder that has a `p3.json` (see
[Project files](../README.md#the-project-file-p3json) in the README). The
extension activates, and the P3 language is used for the `.pas`, `.pp` and
`.inc` files of the project (`p3.pascalFiles`).

- The settings of the server's analysis come from the `p3.json` above each
  file: the mode, `unitPaths`, defines and warnings. A mistake in `p3.json`
  is shown in that file.
- A file outside any project is read in the language mode `p3.lsp.defaultMode`
  (`objfpc` unless you change it to `tp` or `iso`).
- Every open `.pas` or `.pp` file is checked as a program or a unit; a
  diagnostic in another file (a unit it uses, an include file) goes to that
  file.
- Nothing from your workspace runs during the analysis: no generators, no
  compile-time functions.

### Settings

| Setting | Default | |
|---|---|---|
| `p3.lsp.enabled` | `false` | Use `p3-lsp` (live diagnostics and the features above) |
| `p3.lsp.path` | `p3-lsp` | The server executable |
| `p3.lsp.defaultMode` | `objfpc` | Mode of files that no `p3.json` governs |
| `p3.path` | `p3` | The compiler, for build, run, check and the other commands |

### Checking that it works

1. Create `app.pas` in the project with `x := 'a';` where `x` is an
   `integer`. A red squiggle appears as you type, with the message
   `assigning to 'integer' from incompatible type 'char'`: the same text
   `p3 --check app.pas` prints.
2. `F12` (or `Ctrl`/`Cmd`+click) on a name goes to its declaration; hovering
   shows its signature and the comment above it.
3. `Ctrl+Space` after a `.` lists the members of the expression's type.

### Troubleshooting

- **No squiggles, and `p3-lsp started` is missing from the `P3` output
  channel.** `p3.lsp.enabled` is off, or the window was not reloaded. If VS
  Code shows `cannot start p3-lsp`, `p3.lsp.path` is wrong.
- **`p3-lsp` runs but every file shows the same error about a unit.** The
  server found no `p3.json`, so it does not know the project's `unitPaths`.
  Open the folder that holds the `p3.json`, not a folder above or below it.
- **The messages differ from `p3` on the command line.** They come from
  different builds. Use the `p3` and `p3-lsp` of the same build directory.
- **Files are not coloured as P3.** `p3.pascalFiles` is off, or the file is
  outside a folder with a `p3.json`; pick `P3` in the language selector at the
  bottom right.
- **To see the conversation** between VS Code and the server, run the server by
  hand with the same input as the editor sends: `p3-lsp` reads and writes
  `Content-Length`-framed JSON on standard input and output
  (`tests/lsp/lsp-session.py` is a small driver for it).

### The self-hosted server (experimental)

The self-hosted compiler has its own `p3-lsp` (`selfhost/p3lsp.pas`) that
answers diagnostics for now. It runs each analysis as a child process of the
self-hosted compiler, so it needs it named:

```sh
p3 --mode=tp -I selfhost selfhost/p3lsp.pas -o p3-lsp-self
P3_LSP_COMPILER=/path/to/p3-self ./p3-lsp-self        # or --compiler=/path/to/p3-self
```

Point `p3.lsp.path` at it to use it from VS Code. Definition, hover, outline
and the rest are not ported yet, so VS Code shows only diagnostics.
