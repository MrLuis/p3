# p3-lsp, the p3 language server

`p3-lsp` speaks the [Language Server Protocol](https://microsoft.github.io/language-server-protocol/)
on standard input and output. It is built with p3 (`bin/p3-lsp`). What it does
today (milestones M1 to M6 of `localdocs/lsp-plan.md`): **diagnostics as you
type**, the same messages and positions as `p3 --check`, over the editor's
unsaved text; **Go to Definition**, **Hover** (the declaration, and the comment
above it) and the **outline** (Document Symbols), from an index of the checked
program; **completion** and **signature help** on code as it is typed.

- Completion is offered after a dot (the members of the expression's type: a
  class's with its ancestors', a record's, an interface's, a scoped
  enumeration's; through a type's name too), on a name (what is visible:
  locals and parameters, the enclosing routines, `Self` and the class of a
  method, the module, the used units, the predeclared names), and in a `uses`
  clause (the units next to the file, in `unitPaths` and in the unit library).
  Private and protected members are offered where the language allows them.
  On a word, the names of the units not used yet (next to the file, in
  `unitPaths`, in the unit library) that start as it does are offered too,
  and accepting one adds its unit to `uses`.
  Not yet: members from helpers (`'text'.` or `arr.`), names a `with` brings
  in, and snippets.
- **Find References**, **Document Highlight**, **Rename** (with `prepareRename`) and
  **Workspace Symbols** work over the open files and the main program of each
  project (`"main"` in `p3.json`, also for the workspace folders the client
  opens); the program's index holds the units it uses. A method and the
  methods that override it are one name.
- Rename is meant to leave a project that compiles, so it refuses what it could
  not do completely, with the reason in the error the client shows: predeclared
  names and those of p3's unit library; a program, and a unit when the client
  cannot rename files; a name that is also written in a directive, a macro or a
  conditional section (the analysis sees only the code a build keeps), or in a
  unit that no analysed program uses; a name already declared in the same
  scope; a file with unsaved changes that do not parse. Then it analyses the
  project once more with the edits made, and refuses if that has an error it
  did not have (a variable that would hide a routine, for one).
- **Renaming a unit renames its file.** With a client that applies `RenameFile`
  operations (`workspaceEdit.documentChanges` and `resourceOperations`), rename
  on a unit's name answers `documentChanges`: the heading, every `uses` and
  every `unit.name` qualifier, then the file renamed to the new name (its
  extension kept). When the client renames a unit's file itself,
  `workspace/willRenameFiles` gives the same text edits for the file's new
  name. Both refuse a name another unit already has, a unit whose file is not
  named after it, and what would not compile (the check reads the unit at
  its new path; a unit open in the editor but not yet saved is found).
- Signature help (after `(` and `,`) shows the routine, its overloads, and the
  parameter the cursor is at; for routines, methods and constructors, not yet
  for calls through a procedural variable.
- **Folding ranges** come from the text as it is (so they work while a file
  does not parse): `begin`/`case`/`try`/`asm` and `record`/`class`/`object`/
  `interface` types up to their `end` (which stays visible), `repeat` to
  `until`, multi-line comments, `{$region}` and `{$ifdef}` sections.
- **Semantic tokens** (full document) colour the names the checker resolved:
  units, types, classes, interfaces, records, enumerations and their values,
  routines, methods, properties, variables, fields and parameters, with the
  modifiers `declaration`, `readonly` (constants) and `defaultLibrary` (names
  from p3's unit library). Keywords, strings and numbers stay with the
  editor's grammar.
- **Inlay hints** show the type a `var x := e` and a lambda's untyped
  parameter have (`: integer`), and `→ T` after an expression an `operator :=`
  converts.
- **Quick fixes** (code actions, from the diagnostics the editor has): change
  to the name the checker suggests ("did you mean"), insert a missing `;`, add
  the `{$modeswitch}` a feature needs, remove an unused variable declared on a
  line of its own.
- **Add a unit to `uses`** (a quick fix on "use of undeclared identifier" and
  "unknown type name"): the units that can be used (next to the file, in
  `unitPaths`, in the unit library) whose interface declares the name; the
  unit goes to the `uses` clause of the section the name is in (a unit's
  interface or implementation), or a new clause after the heading or the
  section's keyword.
- **Implement interface / override methods** (`refactor.rewrite`): in a
  class declaration, "Implement interface 'I'" for each interface it names
  (with the interfaces `I` inherits) whose methods neither it nor an
  ancestor declares; "Implement abstract methods" when it inherits more than
  one abstract method it does not override; and "Override 'TBase.M'" for
  each virtual method it inherits (`TObject.Destroy` too). Ancestors are
  looked up in the file, then in the units it uses (and those they use).
  The declarations go at the end of the class (an override in the section
  the ancestor declares it in), the bodies after the class's other bodies;
  an override of a method that is not abstract calls `inherited`. Also a
  quick fix on "class 'C' does not implement 'I.M'".
- **Change signature** (`refactor.rewrite`, edits on `codeAction/resolve`):
  on a parameter of a heading, move it left or right, remove it (when
  nothing uses it), make it `var`, `const` or a value parameter; on the
  routine's name in a heading whose parameters differ from its other
  headings', make those and the calls agree with it (parameters match by
  name; a new one without a default is passed by its name). Every heading
  (forward, interface, method, overrides, bodies) and call changes; refused
  if the project would then have new errors. A routine with a single
  heading cannot take a new parameter this way.
- **Extract procedure** (`refactor.extract`, edits on `codeAction/resolve`):
  the statements selected in a routine's block become a procedure nested in
  it, declared before its `begin` (it sees the routine's parameters and
  locals, so it needs none of its own); in a program's main block, a
  procedure before it. The selection becomes a call. Not offered for part
  of a statement or for statements that `exit`; refused if the file would
  then have new errors (a `break` outside its loop, say).
- **Extract variable** (`refactor.extract`) and **inline variable**
  (`refactor.inline`), edits on `codeAction/resolve`: a selected expression
  becomes `var Value := …;` on a line before its statement (not in a
  condition or a lone `then`/`else`/`do` branch, where that would change
  how often it runs); a variable assigned once (`var x := e`, or one
  statement `x := e` before its reads) has its reads replaced by `e`
  (parenthesised unless a name, literal or call), its declaration and
  assignment removed, unless what `e` reads is assigned in between. Both
  refused if the file would then have new errors.
- **Remove `with`** (`refactor.rewrite`, edit on `codeAction/resolve`), on
  a with statement's header: each name its body finds through the with is
  prefixed with its record (`with r do x := 1` becomes `r.x := 1`; with
  `with a, b do` the names in `b` that `a` gives are prefixed too), the
  header goes, and a `begin … end` body that is a statement of a list is
  unwrapped and dedented. Names found through `Self` stay. Not offered when
  a record calls a function or the body assigns to what a record reads;
  refused if the file would then have new errors.
- **Encapsulate field** (`refactor.rewrite`, edit on `codeAction/resolve`),
  on a field of a class (declared alone, of a named type) or a use of it:
  the field (`FName` for `name`) moves to a `private` section at the end of
  the class with a getter `GetName` and a setter `SetName`, and a property
  `name` of the field's visibility (`public` for a private field) reads and
  writes through them; their bodies go with the class's. The class's own
  methods then use the field, everything else (in any file) the property.
  Refused if the project would then have new errors (a property cannot be
  a `var` argument).
- **Make public / private, move to another unit** (`refactor.rewrite`, edits
  on `codeAction/resolve`), on a routine of a unit or program (not a method,
  not a local routine). Make public: its heading goes to the unit's
  interface (a forward declaration of it goes). Make private (not offered
  when another file uses it): the interface's heading goes, and a forward
  declaration comes when the unit uses the routine above its body. Move to
  unit `U`, for each unit of the project the file uses: the body and the
  comment lines right above it go to the end of `U`'s implementation, its
  heading to `U`'s interface, and its other headings go; other files that
  use the routine then name `U` (`src.Name` becomes `U.Name`) and get `U`
  in their `uses`. Refused if the project would then have new errors (the
  routine needs something `U` cannot see).
- **Organise uses** (`source.organizeImports`): the units nothing of which
  the file uses are removed (what the analysis resolved to their files, and
  any word of the text, conditional sections too, that one of them
  declares), unless they have an initialization section or an include file;
  a unit of a unit's interface clause used only in the implementation moves
  to the implementation's clause; each clause is sorted, unless two of its
  units declare a name the file uses (the order decides which one it is).
  A clause with a comment or directive in it stays as it is. Offered when
  the text is the one last analysed.
- **Class completion** (as Lazarus' Ctrl+Shift+C; a `refactor.rewrite` code
  action, from a class declaration or one of its method bodies, and a quick
  fix on "declared but never implemented" and "has no method"): the methods a
  class, object, record or helper declares without a body get an empty one
  (abstract and external ones excepted), with the heading's default values
  left out; the bodies without a declaration get one, at the end of the class.
  New bodies go after the class's last body, else after the last routine below
  the class, else before the main block (a program) or at the end of the
  implementation section (a unit). It reads the text as it is, so it works
  while the file has those errors; of a conditional section (`{$ifdef}`) it
  reads the first branch. Overloads are told apart by their parameters'
  types. Not yet: nested classes, and bodies in another file (an include).
- **Generated code.** The server never runs a generator. A project that lists
  `generators` has its units' generated code (`generatedDir`, `gen` by
  default) read as the last build left it, and spliced in as the compiler does;
  the editor sees the source as written, with names the generator declared
  known and their definition in the generated file. Before a first build there
  is no generated code, and the types that need it report errors until there is.
- How: the server edits a copy of the text so the code parses (a placeholder
  name after the dot; the argument list cut at its parenthesis), checks it with
  the tolerant analysis, and answers from the checked tree. The file on disk
  and the editor's text are untouched.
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
- An analysis is kept, and used again while what it read is unchanged: its
  files (the open ones as edited), the names of the sources in the directories
  searched, and `p3.json`. So an edit analyses again only the programs and
  units that read the file. It is not kept if a file could not be found, or if
  the project has source generators. `P3_LSP_TRACE=1` says on standard error
  what is analysed.
- It never runs anything from the workspace: no generators, no compiletime
  functions (their constants stay unevaluated, as in `--emit-ast`).
- Options: `--debounce-ms=N` (150: the quiet time before analysing after an
  edit), `--default-mode=iso|tp|objfpc|delphi`; `--dump-index FILE [-I DIR]` prints the symbol
  index (for tests). Positions are UTF-8 if the client offers
  them, else UTF-16. A byte order mark is a character of the first line in the
  text the editor sends, and is not counted in a file read from disk.

## Installing

`p3-lsp` is in the packages (Linux, macOS, Windows) next to `p3`, in `bin/`; a
`cmake --install` puts it there. It finds p3's units the way `p3` does, from
`../lib/pascal`.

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

## The self-hosted server

`selfhost/p3lsp.pas` is the same server written in Pascal; it runs the
self-hosted compiler (`p3 --lsp-analyze`) as a child process for each
analysis. It answers every request the C++ server does, and the transcripts in
`tests/lsp` pass with either. `ninja p3-lsp-self` builds it
(`build/bin/p3-lsp-self`); `ninja check-lsp-selfhost` runs those tests with it
(`P3_LSP_UNDER_TEST` is the server, `P3_LSP_COMPILER` the compiler it runs),
and CI does so on each platform.
