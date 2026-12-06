'use strict';
const vscode = require('vscode');
const path = require('path');
const cp = require('child_process');
const lib = require('./lib');
const { startLsp, stopLsp, lspActive } = require('./lsp');

let diagnostics;
let out;
let safetyBar;
const safetyMarks = new Map(); // absolute file -> [{kind, form, line, column}]
const safetyDecorations = {};

const cfg = () => vscode.workspace.getConfiguration('p3');
const p3Path = () => cfg().get('path') || 'p3';

function folderOf(uri) {
  return (uri && vscode.workspace.getWorkspaceFolder(uri)) || (vscode.workspace.workspaceFolders || [])[0];
}

/** Directory of the p3.json governing a file (or the first workspace folder's). */
function projectDirFor(uri) {
  const f = folderOf(uri);
  const start = uri && uri.scheme === 'file' ? path.dirname(uri.fsPath) : f && f.uri.fsPath;
  if (!start) return undefined;
  return lib.findProjectDir(start, f && f.uri.fsPath);
}

/** Runs p3 with `input` on its standard input: {code, stdout, stderr}. */
function execP3Stdin(args, cwd, input) {
  return new Promise((resolve) => {
    const child = cp.spawn(p3Path(), args, { cwd });
    let stdout = '', stderr = '';
    child.stdout.on('data', (d) => { stdout += d; });
    child.stderr.on('data', (d) => { stderr += d; });
    child.on('error', (err) => resolve({ code: -1, stdout, stderr, err }));
    child.on('close', (code) => resolve({ code, stdout, stderr }));
    child.stdin.on('error', () => {});
    child.stdin.end(input);
  });
}

function execP3(args, cwd) {
  return new Promise((resolve) => {
    cp.execFile(p3Path(), args, { cwd, maxBuffer: 64 * 1024 * 1024 }, (err, stdout, stderr) => {
      resolve({ code: err ? (typeof err.code === 'number' ? err.code : -1) : 0, stdout, stderr, err });
    });
  });
}

// --- Diagnostics (p3 --check on save) ---------------------------------------
async function checkFile(doc) {
  if (lspActive()) return; // the language server does it, live
  if (!cfg().get('checkOnSave') || doc.uri.scheme !== 'file') return;
  const dir = projectDirFor(doc.uri);
  const args = ['--fdiagnostics-color=never', '--check'];
  const wantSafety = cfg().get('safetyReport');
  if (wantSafety) args.push('--verbose=json');
  let cwd;
  if (dir) {
    cwd = dir; // the project's settings apply; check the saved file itself
    args.push(doc.uri.fsPath);
  } else {
    cwd = path.dirname(doc.uri.fsPath);
    args.push(doc.uri.fsPath);
  }
  const r = await execP3(args, cwd);
  if (r.err && r.err.code === 'ENOENT') { out.appendLine('p3 not found: set "p3.path"'); return; }
  const byFile = new Map();
  for (const d of lib.parseDiagnostics(r.stderr + '\n' + r.stdout)) {
    const file = path.resolve(cwd, d.file);
    const line = Math.max(0, d.line - 1), col = Math.max(0, d.column - 1);
    const range = new vscode.Range(line, col, line, col + 1);
    const sev = { error: vscode.DiagnosticSeverity.Error, warning: vscode.DiagnosticSeverity.Warning, note: vscode.DiagnosticSeverity.Information }[d.severity];
    if (!byFile.has(file)) byFile.set(file, []);
    byFile.get(file).push(new vscode.Diagnostic(range, d.message, sev));
  }
  if (wantSafety) {
    const report = lib.parseReport(r.stderr + '\n' + r.stdout);
    if (report) { lib.applyReport(safetyMarks, report, cwd); refreshSafety(); }
  }
  diagnostics.delete(doc.uri);
  for (const [file, list] of byFile) diagnostics.set(vscode.Uri.file(file), list);
  if (!byFile.size) diagnostics.set(doc.uri, []);
}

// --- Safety telemetry (p3 --verbose=json): unsafe / unchecked regions -------------
const KIND_STYLE = {
  unsafe: { background: 'rgba(255, 140, 0, 0.14)', ruler: 'rgba(255, 140, 0, 0.8)' },
  unchecked: { background: 'rgba(230, 200, 0, 0.12)', ruler: 'rgba(230, 200, 0, 0.8)' },
  checked: { background: 'rgba(0, 160, 120, 0.10)', ruler: 'rgba(0, 160, 120, 0.8)' },
};

function refreshSafety() {
  if (!safetyBar) return;
  const t = lib.safetyTotals(safetyMarks);
  const any = t.unsafe + t.unchecked + t.checked > 0;
  safetyBar.text = lib.safetyText(t);
  safetyBar.tooltip = 'P3 safety report: ' + t.unsafe + ' unsafe, ' + t.unchecked + ' unchecked, ' + t.checked + ' checked regions. Click to list.';
  if (safetyMarks.size && cfg().get('safetyReport')) safetyBar.show(); else safetyBar.hide();
  for (const ed of vscode.window.visibleTextEditors) {
    const byKind = { unsafe: [], unchecked: [], checked: [] };
    if (cfg().get('safetyReport') && ed.document.uri.scheme === 'file') {
      for (const m of safetyMarks.get(path.resolve(ed.document.uri.fsPath)) || []) {
        const line = Math.max(0, m.line - 1);
        byKind[m.kind].push({ range: new vscode.Range(line, 0, line, 0), hoverMessage: m.kind + ' ' + m.form });
      }
    }
    for (const k of Object.keys(byKind)) ed.setDecorations(safetyDecorations[k], byKind[k]);
  }
  return any;
}

async function showSafety() {
  const items = [];
  for (const [file, list] of safetyMarks)
    for (const m of list) items.push({ label: m.kind + ' ' + m.form, description: path.basename(file) + ':' + m.line, detail: file, file, m });
  if (!items.length) { vscode.window.showInformationMessage('P3: no unsafe, unchecked or checked regions in the files checked so far.'); return; }
  items.sort((a, b) => a.detail.localeCompare(b.detail) || a.m.line - b.m.line);
  const pick = await vscode.window.showQuickPick(items, { title: 'P3 safety report', matchOnDescription: true, matchOnDetail: true });
  if (!pick) return;
  const doc = await vscode.workspace.openTextDocument(vscode.Uri.file(pick.file));
  const pos = new vscode.Position(pick.m.line - 1, Math.max(0, pick.m.column - 1));
  await vscode.window.showTextDocument(doc, { selection: new vscode.Range(pos, pos) });
}

// --- Formatting (p3 fmt) --------------------------------------------------------
const formatter = {
  async provideDocumentFormattingEdits(doc, options) {
    const dir = doc.uri.scheme === 'file' ? path.dirname(doc.uri.fsPath) : undefined;
    const r = await execP3Stdin(['fmt', '--indent=' + Math.min(16, Math.max(1, options.tabSize || 2)), '-'], dir, doc.getText());
    if (r.err && r.err.code === 'ENOENT') { vscode.window.showErrorMessage('P3: p3 not found: set "p3.path"'); return []; }
    if (r.code !== 0) { out.appendLine('p3 fmt: ' + (r.stderr || 'failed').trim()); return []; }
    if (r.stdout === doc.getText()) return [];
    const last = doc.lineAt(doc.lineCount - 1);
    return [vscode.TextEdit.replace(new vscode.Range(0, 0, last.lineNumber, last.text.length), r.stdout)];
  },
};

// --- Tasks -------------------------------------------------------------------
function makeTask(def, scope, dir) {
  const args = lib.taskArgs(def);
  const line = [lib.quote(p3Path()), ...args.map(lib.quote)].join(' ');
  const label = 'p3: ' + def.command + (def.profile && def.profile !== 'default' ? ' (' + def.profile + ')' : '') + (def.task ? ' [' + def.task + ']' : '');
  let exec;
  if (def.command === 'run') {
    const proj = lib.readProject(dir) || {};
    const exe = lib.projectOutput(dir, proj);
    exec = new vscode.ShellExecution(line + ' && ' + lib.quote(exe), { cwd: dir });
  } else {
    exec = new vscode.ShellExecution(line, { cwd: dir });
  }
  const t = new vscode.Task(def, scope, label, 'p3', exec, '$p3');
  if (def.command === 'build' && (!def.profile || def.profile === 'default')) t.group = vscode.TaskGroup.Build;
  return t;
}

const taskProvider = {
  async provideTasks() {
    const tasks = [];
    const files = await vscode.workspace.findFiles('**/p3.json', '**/node_modules/**', 50);
    for (const f of files) {
      const dir = path.dirname(f.fsPath);
      const scope = vscode.workspace.getWorkspaceFolder(f) || vscode.TaskScope.Workspace;
      const defs = [{ command: 'build' }, { command: 'build', profile: 'debug' }, { command: 'build', profile: 'release' }, { command: 'check' }, { command: 'run' }];
      for (const t of ((lib.readProject(dir) || {}).tasks || [])) if (t && t.name) defs.push({ command: 'build', task: t.name });
      for (const d of defs) tasks.push(makeTask({ type: 'p3', ...d }, scope, dir));
    }
    return tasks;
  },
  resolveTask(task) {
    const def = task.definition;
    if (!def || !def.command) return undefined;
    const f = folderOf();
    const dir = def.project ? path.resolve(f ? f.uri.fsPath : '.', def.project) : (f && f.uri.fsPath);
    if (!dir) return undefined;
    return makeTask(def, task.scope || vscode.TaskScope.Workspace, dir);
  },
};

async function runProjectTask(command) {
  const ed = vscode.window.activeTextEditor;
  const dir = projectDirFor(ed && ed.document.uri);
  if (!dir) { vscode.window.showErrorMessage('P3: no p3.json found for this file.'); return; }
  const f = folderOf(ed && ed.document.uri) || vscode.TaskScope.Workspace;
  await vscode.tasks.executeTask(makeTask({ type: 'p3', command }, f, dir));
}

// --- Debugging ---------------------------------------------------------------
function installedExtensions() { return vscode.extensions.all.map((e) => e.id); }

const debugProvider = (context) => ({
  async resolveDebugConfiguration(folder, config) {
    if (!config.type) { config = { type: 'p3', request: 'launch', name: 'Debug P3 project' }; }
    const f = folder || folderOf();
    const root = f ? f.uri.fsPath : process.cwd();
    const dir = config.project ? path.resolve(root, config.project) : projectDirFor(vscode.window.activeTextEditor && vscode.window.activeTextEditor.document.uri) || root;
    const proj = lib.readProject(dir) || {};
    const program = config.program ? path.resolve(root, config.program) : lib.projectOutput(dir, proj);
    // Build with debug information first (the project's own settings, plus -g -O0).
    const build = await execP3(['--fdiagnostics-color=never', '-g', '-O0'], dir);
    if (build.code !== 0) {
      out.appendLine(build.stderr + build.stdout);
      out.show(true);
      vscode.window.showErrorMessage('P3: the build failed; see the P3 output.');
      return undefined;
    }
    const backend = lib.pickBackend(config.backend, installedExtensions());
    return lib.backendConfig(backend, config, { program, cwd: dir, debugDir: path.join(context.extensionPath, 'debug') });
  },
});

// --- Inspect IR / assembly -----------------------------------------------------
const inspectContents = new Map();
const inspectEmitter = new vscode.EventEmitter();

async function inspect(kind) {
  const ed = vscode.window.activeTextEditor;
  if (!ed || ed.document.uri.scheme !== 'file') return;
  await ed.document.save();
  const dir = projectDirFor(ed.document.uri) || path.dirname(ed.document.uri.fsPath);
  const opt = '-O' + cfg().get('inspect.optimize');
  const args = ['--fdiagnostics-color=never', kind === 'ir' ? '--emit-llvm' : '-S', opt, '-o', '-', ed.document.uri.fsPath];
  const r = await execP3(args, dir);
  const name = path.basename(ed.document.uri.fsPath);
  const uri = vscode.Uri.parse('p3-inspect:' + encodeURIComponent(name + (kind === 'ir' ? '.ll' : '.s')));
  inspectContents.set(uri.toString(), r.code === 0 ? r.stdout : r.stderr + r.stdout);
  inspectEmitter.fire(uri);
  const doc = await vscode.workspace.openTextDocument(uri);
  await vscode.languages.setTextDocumentLanguage(doc, kind === 'ir' ? 'p3-llvm-ir' : 'asm');
  await vscode.window.showTextDocument(doc, { viewColumn: vscode.ViewColumn.Beside, preview: true, preserveFocus: true });
}

// --- New project ---------------------------------------------------------------
async function newProject() {
  const name = await vscode.window.showInputBox({ prompt: 'Project name (a Pascal identifier)', validateInput: (v) => (/^[A-Za-z_]\w*$/.test(v) ? undefined : 'letters, digits and _, not starting with a digit') });
  if (!name) return;
  const mode = await vscode.window.showQuickPick(['objfpc', 'tp', 'iso'], { placeHolder: 'Language mode' });
  if (!mode) return;
  const parent = await vscode.window.showOpenDialog({ canSelectFolders: true, canSelectFiles: false, openLabel: 'Create here', defaultUri: (vscode.workspace.workspaceFolders || [])[0] && vscode.workspace.workspaceFolders[0].uri });
  if (!parent || !parent[0]) return;
  const r = await execP3(['init', name, '--mode=' + mode], parent[0].fsPath);
  if (r.code !== 0) { vscode.window.showErrorMessage('P3: ' + (r.stderr || r.stdout).trim()); return; }
  const dir = vscode.Uri.joinPath(parent[0], name);
  const open = await vscode.window.showInformationMessage('Created ' + name, 'Open folder');
  if (open) vscode.commands.executeCommand('vscode.openFolder', dir);
}

// --- Test Explorer (p3 test) ----------------------------------------------------
let testController;
const testItems = new Map(); // test id (Unit.Procedure) -> TestItem

function testRoot(uri) {
  const f = folderOf(uri);
  return f && (lib.findProjectDir(f.uri.fsPath, f.uri.fsPath) || f.uri.fsPath);
}

/** Lists the project's tests (p3 test --list --json) and rebuilds the tree. */
async function refreshTests() {
  const root = testRoot();
  if (!root || !testController) return;
  const r = await execP3(lib.testArgs(undefined, true), root);
  const res = lib.parseTestResult(r.stdout);
  if (!res) { // no "tests" in the project, or a unit that does not compile
    testController.items.replace([]);
    testItems.clear();
    return;
  }
  const files = [];
  testItems.clear();
  for (const [file, tests] of lib.testsByFile(res, root)) {
    const uri = vscode.Uri.file(file);
    const fileItem = testController.createTestItem(file, path.basename(file), uri);
    fileItem.canResolveChildren = false;
    for (const t of tests) {
      const item = testController.createTestItem(t.name, t.name.slice(t.name.indexOf('.') + 1), uri);
      const line = Math.max(0, (t.line || 1) - 1);
      item.range = new vscode.Range(line, 0, line, 0);
      fileItem.children.add(item);
      testItems.set(t.name, item);
    }
    files.push(fileItem);
  }
  testController.items.replace(files);
}

async function runTests(request, token) {
  const root = testRoot();
  const run = testController.createTestRun(request);
  if (!root) { run.end(); return; }
  // what to run: the requested items (a test's name; a unit's tests: the unit's name and a dot), or all
  const roots = request.include && request.include.length ? [...request.include] : [undefined];
  const done = new Set();
  for (const item of roots) {
    if (token.isCancellationRequested) break;
    let filter;
    if (item && item.parent) filter = item.id; // a test
    else if (item) { const first = [...item.children].map(([, c]) => c.id)[0]; filter = first ? first.slice(0, first.indexOf('.') + 1) : undefined; }
    const targets = [];
    if (!item) testItems.forEach((t) => targets.push(t));
    else if (item.parent) targets.push(item);
    else item.children.forEach((c) => targets.push(c));
    targets.forEach((t) => run.started(t));
    const r = await execP3(lib.testArgs(filter, false), root);
    const res = lib.parseTestResult(r.stdout);
    if (!res) {
      const text = (r.stderr || r.stdout).trim() || 'p3 test failed';
      targets.forEach((t) => run.errored(t, new vscode.TestMessage(text)));
      out.appendLine(text);
      continue;
    }
    for (const t of res.tests || []) {
      const ti = testItems.get(t.name);
      if (!ti || done.has(t.name)) continue;
      done.add(t.name);
      if (t.status === 'ok') run.passed(ti);
      else {
        const m = new vscode.TestMessage(t.message || 'failed');
        m.location = new vscode.Location(ti.uri, new vscode.Position(Math.max(0, (t.line || 1) - 1), 0));
        run.failed(ti, m);
      }
    }
  }
  run.end();
}

function setupTests(context) {
  testController = vscode.tests.createTestController('p3', 'P3');
  testController.createRunProfile('Run', vscode.TestRunProfileKind.Run, runTests, true);
  testController.refreshHandler = refreshTests;
  context.subscriptions.push(testController);
  let timer;
  context.subscriptions.push(vscode.workspace.onDidSaveTextDocument((d) => {
    if (d.languageId !== 'p3') return;
    clearTimeout(timer);
    timer = setTimeout(refreshTests, 500);
  }));
  refreshTests();
}

// --- Claim .pas files in P3 projects ----------------------------------------------
function claim(doc) {
  if (!cfg().get('pascalFiles') || doc.uri.scheme !== 'file') return;
  if (!/\.(pas|pp|inc|dpr|lpr)$/i.test(doc.uri.fsPath) || doc.languageId === 'p3') return;
  if (projectDirFor(doc.uri)) vscode.languages.setTextDocumentLanguage(doc, 'p3');
}

function activate(context) {
  out = vscode.window.createOutputChannel('P3');
  diagnostics = vscode.languages.createDiagnosticCollection('p3');
  safetyBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 50);
  safetyBar.command = 'p3.showSafety';
  for (const k of Object.keys(KIND_STYLE)) {
    safetyDecorations[k] = vscode.window.createTextEditorDecorationType({
      isWholeLine: true,
      backgroundColor: KIND_STYLE[k].background,
      overviewRulerColor: KIND_STYLE[k].ruler,
      overviewRulerLane: vscode.OverviewRulerLane.Right,
    });
    context.subscriptions.push(safetyDecorations[k]);
  }
  context.subscriptions.push(safetyBar);
  context.subscriptions.push(
    out, diagnostics,
    vscode.tasks.registerTaskProvider('p3', taskProvider),
    vscode.debug.registerDebugConfigurationProvider('p3', debugProvider(context)),
    vscode.workspace.registerTextDocumentContentProvider('p3-inspect', {
      onDidChange: inspectEmitter.event,
      provideTextDocumentContent: (uri) => inspectContents.get(uri.toString()) || '',
    }),
    vscode.languages.registerDocumentFormattingEditProvider('p3', formatter),
    vscode.window.onDidChangeVisibleTextEditors(refreshSafety),
    vscode.workspace.onDidChangeConfiguration((e) => { if (e.affectsConfiguration('p3.safetyReport')) refreshSafety(); }),
    vscode.commands.registerCommand('p3.showSafety', showSafety),
    vscode.workspace.onDidSaveTextDocument((d) => { if (d.languageId === 'p3') checkFile(d); }),
    vscode.workspace.onDidOpenTextDocument(claim),
    vscode.commands.registerCommand('p3.newProject', newProject),
    vscode.commands.registerCommand('p3.build', () => runProjectTask('build')),
    vscode.commands.registerCommand('p3.check', () => runProjectTask('check')),
    vscode.commands.registerCommand('p3.run', () => runProjectTask('run')),
    vscode.commands.registerCommand('p3.inspectIR', () => inspect('ir')),
    vscode.commands.registerCommand('p3.inspectAsm', () => inspect('asm')),
  );
  vscode.workspace.textDocuments.forEach(claim);
  setupTests(context);
  startLsp(context, out);
  context.subscriptions.push(vscode.workspace.onDidChangeConfiguration(async (e) => {
    if (e.affectsConfiguration('p3.lsp')) { await stopLsp(); await startLsp(context, out); }
  }));
}

function deactivate() { return stopLsp(); }

module.exports = { activate, deactivate };
