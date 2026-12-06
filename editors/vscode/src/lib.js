'use strict';
// Logic of the extension that does not need the vscode module (tested by test/run.js).
const fs = require('fs');
const path = require('path');

const DIAG_RE = /^(.+?):(\d+):(\d+):\s+(fatal error|error|warning|note):\s+(.*)$/;

/** Parses the compiler's diagnostics: [{file, line, column, severity, message}] (1-based). */
function parseDiagnostics(text) {
  const out = [];
  for (const raw of text.split(/\r?\n/)) {
    const m = DIAG_RE.exec(raw);
    if (m) out.push({ file: m[1], line: +m[2], column: +m[3], severity: m[4] === 'fatal error' ? 'error' : m[4], message: m[5] });
  }
  return out;
}

/** The nearest directory at or above `dir` holding a p3.json, or undefined. */
function findProjectDir(dir, stopAt) {
  let d = path.resolve(dir);
  const stop = stopAt ? path.resolve(stopAt) : path.parse(d).root;
  for (;;) {
    if (fs.existsSync(path.join(d, 'p3.json'))) return d;
    if (d === stop || path.dirname(d) === d) return undefined;
    d = path.dirname(d);
  }
}

/** Reads p3.json (the compiler's JSON has no comments); undefined if missing or malformed. */
function readProject(dir) {
  try { return JSON.parse(fs.readFileSync(path.join(dir, 'p3.json'), 'utf8')); } catch (e) { return undefined; }
}

/** The executable a project builds, absolute; with .exe on Windows. */
function projectOutput(dir, proj, platform) {
  platform = platform || process.platform;
  let out = proj && proj.output;
  if (!out) {
    const main = (proj && proj.main) || '';
    out = path.basename(main, path.extname(main)) || 'a.out';
  }
  let abs = path.resolve(dir, out);
  if (platform === 'win32' && !/\.exe$/i.test(abs)) abs += '.exe';
  return abs;
}

/** Command-line arguments (after the p3 executable) for a task definition. */
function taskArgs(def) {
  const a = [];
  if (def.task) a.push('task', def.task);
  a.push('--fdiagnostics-color=never');
  switch (def.command) {
    case 'check': a.push('--check'); break;
    case 'build': case 'run': break;
    default: throw new Error('unknown p3 task command: ' + def.command);
  }
  if (def.profile === 'debug') a.push('-g', '-O0');
  else if (def.profile === 'release') a.push('-O2');
  return a;
}

/** Quotes one word for a shell command line (POSIX and cmd.exe alike: double quotes). */
function quote(s) { return /^[\w@%+=:,./\\-]+$/.test(s) ? s : '"' + s.replace(/(["\\$`])/g, '\\$1') + '"'; }

/** Which debugger backend to use, from what is installed. */
function pickBackend(requested, installed) {
  const has = (id) => installed.includes(id);
  if (requested && requested !== 'auto') return requested;
  if (has('vadimcn.vscode-lldb')) return 'codelldb';
  if (has('ms-vscode.cpptools')) return 'cppdbg';
  return 'lldb-dap';
}

/** The debug configuration handed to the backend. */
function backendConfig(backend, cfg, ctx) {
  const common = { name: cfg.name || 'Debug P3', program: ctx.program, args: cfg.args || [], cwd: cfg.cwd || ctx.cwd, request: 'launch' };
  const pyLldb = ctx.debugDir.replace(/\\/g, '/') + '/p3_lldb.py';
  const pyGdb = ctx.debugDir.replace(/\\/g, '/') + '/p3_gdb.py';
  const syms = [];
  if (cfg.stopOnRuntimeErrors !== false) syms.push('__pas_runtime_error');
  if (cfg.stopOnPascalExceptions) syms.push('__pas_raise');
  if (backend === 'cppdbg') {
    return { ...common, type: 'cppdbg', MIMode: 'gdb', stopAtEntry: false,
      setupCommands: [
        { text: '-enable-pretty-printing', ignoreFailures: true },
        { text: 'source ' + pyGdb, ignoreFailures: true },
        ...syms.map((s) => ({ text: 'break ' + s, ignoreFailures: true })),
      ] };
  }
  const initCommands = ['command script import "' + pyLldb + '"', ...syms.map((s) => 'breakpoint set --name ' + s)];
  if (backend === 'lldb-dap') return { ...common, type: 'lldb-dap', initCommands };
  return { ...common, type: 'lldb', initCommands };
}

/**
 * The report of `p3 --verbose=json` in the compiler's output (one line of
 * JSON with "p3Report"), or undefined.
 */
function parseReport(text) {
  for (const raw of text.split(/\r?\n/)) {
    if (raw.startsWith('{') && raw.includes('"p3Report"')) {
      try { const r = JSON.parse(raw); if (r && r.p3Report) return r; } catch (e) { /* not it */ }
    }
  }
  return undefined;
}

/** Updates `known` (absolute file -> [{kind, form, line, column}], 1-based) with a report's: every file it read is replaced. */
function applyReport(known, report, cwd) {
  for (const f of report.files || []) known.set(path.resolve(cwd, f.path), []);
  for (const m of report.safety || []) {
    const file = path.resolve(cwd, m.file);
    if (!known.has(file)) known.set(file, []);
    known.get(file).push({ kind: m.kind, form: m.form, line: m.line, column: m.column });
  }
}

/** Totals {unsafe, unchecked, checked} over the known marks. */
function safetyTotals(known) {
  const t = { unsafe: 0, unchecked: 0, checked: 0 };
  for (const list of known.values()) for (const m of list) t[m.kind]++;
  return t;
}

/** The status bar text for the totals. */
function safetyText(t) {
  return '$(shield) unsafe ' + t.unsafe + ' \u00b7 unchecked ' + t.unchecked;
}

/**
 * The result of `p3 test --json` in the compiler's output (one line of JSON
 * with "p3Test"): {tests: [{name, file, line, status?, message?}], passed,
 * failed}, or undefined.
 */
function parseTestResult(text) {
  for (const raw of text.split(/\r?\n/)) {
    if (raw.startsWith('{') && raw.includes('"p3Test"')) {
      try { const r = JSON.parse(raw); if (r && r.p3Test) return r; } catch (e) { /* not it */ }
    }
  }
  return undefined;
}

/** The tests of a result grouped by file (absolute, resolved from cwd): Map file -> [test]. */
function testsByFile(result, cwd) {
  const byFile = new Map();
  for (const t of result.tests || []) {
    const file = path.resolve(cwd, t.file);
    if (!byFile.has(file)) byFile.set(file, []);
    byFile.get(file).push(t);
  }
  return byFile;
}

/** The arguments of p3 test for a test (its full name), a unit's tests (the name of the unit and a dot), or all (undefined). */
function testArgs(filter, list) {
  const a = ['--fdiagnostics-color=never', 'test', '--json'];
  if (list) a.push('--list');
  if (filter) a.push('--filter=' + filter);
  return a;
}

module.exports = { parseTestResult, testsByFile, testArgs, parseReport, applyReport, safetyTotals, safetyText, parseDiagnostics, findProjectDir, readProject, projectOutput, taskArgs, quote, pickBackend, backendConfig };
