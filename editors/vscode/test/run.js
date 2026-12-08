'use strict';
// Tests of the extension's logic and static files; no VS Code needed: node test/run.js
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const lib = require('../src/lib');

const root = path.join(__dirname, '..');
let n = 0;
function test(name, f) { f(); n++; console.log('ok - ' + name); }

test('parseDiagnostics', () => {
  const d = lib.parseDiagnostics('a/b.pas:4:5: error: bad thing\n  x := 1;\n  ^\nC:\\p\\c.pas:1:2: warning: careful\nu.pas:3:1: note: see\nnoise\nf.pas:9:9: fatal error: stop');
  assert.deepStrictEqual(d.map((x) => [x.line, x.column, x.severity]), [[4, 5, 'error'], [1, 2, 'warning'], [3, 1, 'note'], [9, 9, 'error']]);
  assert.strictEqual(d[1].file, 'C:\\p\\c.pas');
});

test('problem matcher regexp agrees with parseDiagnostics', () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));
  const re = new RegExp(pkg.contributes.problemMatchers[0].pattern.regexp);
  const m = re.exec('src/app.pas:4:5: error: assigning to x');
  assert.deepStrictEqual([m[1], m[2], m[3], m[4], m[5]], ['src/app.pas', '4', '5', 'error', 'assigning to x']);
});

test('findProjectDir / readProject / projectOutput', () => {
  const t = fs.mkdtempSync(path.join(os.tmpdir(), 'p3ext-'));
  fs.mkdirSync(path.join(t, 'src', 'lib'), { recursive: true });
  fs.writeFileSync(path.join(t, 'p3.json'), '{ "main": "src/app.pas", "output": "bin/app" }');
  assert.strictEqual(lib.findProjectDir(path.join(t, 'src', 'lib'), t), t);
  assert.strictEqual(lib.findProjectDir(path.join(t, 'src'), path.join(t, 'src')), undefined);
  const p = lib.readProject(t);
  assert.strictEqual(lib.projectOutput(t, p, 'linux'), path.join(t, 'bin', 'app'));
  assert.strictEqual(lib.projectOutput(t, p, 'win32'), path.join(t, 'bin', 'app') + '.exe');
  assert.strictEqual(lib.projectOutput(t, { main: 'src/x.pas' }, 'linux'), path.join(t, 'x'));
  fs.writeFileSync(path.join(t, 'p3.json'), '{ broken');
  assert.strictEqual(lib.readProject(t), undefined);
});

test('parseTestResult / testsByFile / testArgs', () => {
  const line = '{"failed":1,"p3Test":1,"passed":1,"tests":[{"file":"tests/a.pas","line":4,"name":"a.One","status":"ok"},{"file":"tests/a.pas","line":6,"message":"no","name":"a.Two","status":"fail"}]}';
  const r = lib.parseTestResult('noise\n' + line + '\n');
  assert.strictEqual(r.failed, 1);
  assert.strictEqual(lib.parseTestResult('nothing'), undefined);
  assert.strictEqual(lib.parseTestResult('{ "p3Test": broken'), undefined);
  const by = lib.testsByFile(r, path.join(path.sep, 'w'));
  assert.deepStrictEqual([...by.keys()], [path.join(path.sep, 'w', 'tests', 'a.pas')]);
  assert.strictEqual([...by.values()][0].length, 2);
  assert.deepStrictEqual(lib.testArgs('a.', false), ['--fdiagnostics-color=never', 'test', '--json', '--filter=a.']);
  assert.deepStrictEqual(lib.testArgs(undefined, true), ['--fdiagnostics-color=never', 'test', '--json', '--list']);
});

test('parseReport / applyReport / safetyTotals', () => {
  const rep = { p3Report: 1, files: [{ path: 'a.pas', lines: 9 }, { path: 'u.pas', lines: 3 }],
    safety: [{ kind: 'unsafe', form: 'block', file: 'a.pas', line: 5, column: 3 }, { kind: 'unchecked', form: 'expression', file: 'a.pas', line: 8, column: 7 }] };
  const text = 'a.pas:1:1: warning: x\n' + JSON.stringify(rep) + '\nnoise';
  assert.deepStrictEqual(lib.parseReport(text), rep);
  assert.strictEqual(lib.parseReport('p3: report: ok\n{"files":[]}'), undefined);
  const known = new Map();
  lib.applyReport(known, rep, '/w');
  assert.deepStrictEqual(lib.safetyTotals(known), { unsafe: 1, unchecked: 1, checked: 0 });
  assert.deepStrictEqual(known.get(path.resolve('/w', 'u.pas')), []);
  lib.applyReport(known, { p3Report: 1, files: [{ path: 'a.pas', lines: 9 }], safety: [] }, '/w');
  assert.deepStrictEqual(lib.safetyTotals(known), { unsafe: 0, unchecked: 0, checked: 0 });
  assert.ok(lib.safetyText({ unsafe: 2, unchecked: 1, checked: 0 }).includes('unsafe 2'));
});

test('taskArgs', () => {
  assert.deepStrictEqual(lib.taskArgs({ command: 'build' }), ['--fdiagnostics-color=never']);
  assert.deepStrictEqual(lib.taskArgs({ command: 'check', profile: 'release' }), ['--fdiagnostics-color=never', '--check', '-O2']);
  assert.deepStrictEqual(lib.taskArgs({ command: 'build', profile: 'debug', task: 'dev' }), ['task', 'dev', '--fdiagnostics-color=never', '-g', '-O0']);
  assert.throws(() => lib.taskArgs({ command: 'nope' }));
});

test('quote', () => {
  assert.strictEqual(lib.quote('p3'), 'p3');
  assert.strictEqual(lib.quote('/my dir/p3'), '"/my dir/p3"');
});

test('pickBackend', () => {
  assert.strictEqual(lib.pickBackend('auto', ['vadimcn.vscode-lldb', 'ms-vscode.cpptools']), 'codelldb');
  assert.strictEqual(lib.pickBackend('auto', ['ms-vscode.cpptools']), 'cppdbg');
  assert.strictEqual(lib.pickBackend(undefined, []), 'lldb-dap');
  assert.strictEqual(lib.pickBackend('cppdbg', ['vadimcn.vscode-lldb']), 'cppdbg');
});

test('p3.natvis names the types the compiler emits for CodeView', () => {
  const x = fs.readFileSync(path.join(root, 'debug', 'p3.natvis'), 'utf8');
  assert.ok(x.includes('<Type Name="ansistring">'));
  assert.ok(x.includes('<Type Name="array of *">'));
  assert.ok(x.includes('<Type Name="shortstring&lt;*&gt;">'));
  // balanced tags (a smoke test for the XML, which is not parsed here)
  const open = (x.match(/<[A-Za-z][^>]*[^/]>/g) || []).length;
  const close = (x.match(/<\/[A-Za-z]+>/g) || []).length;
  assert.strictEqual(open, close);
  // the comment has no "--" (not allowed in XML)
  const comment = x.match(/<!--([\s\S]*?)-->/)[1];
  assert.ok(!comment.includes('--'));
});

test('the package keeps the runtime dependencies', () => {
  const ignored = fs.readFileSync(path.join(root, '.vscodeignore'), 'utf8').split(/\r?\n/);
  assert.ok(!ignored.some((l) => l.startsWith('node_modules')));
});

test('backendConfig', () => {
  const ctx = { program: '/p/bin/app', cwd: '/p', debugDir: 'C:\\ext\\debug' };
  const l = lib.backendConfig('codelldb', { stopOnPascalExceptions: true }, ctx);
  assert.strictEqual(l.type, 'lldb');
  assert.deepStrictEqual(l.initCommands, ['command script import "C:/ext/debug/p3_lldb.py"', 'breakpoint set --name __pas_runtime_error', 'breakpoint set --name __pas_raise']);
  const g = lib.backendConfig('cppdbg', { stopOnRuntimeErrors: false }, ctx);
  assert.strictEqual(g.type, 'cppdbg');
  assert.ok(g.setupCommands.some((c) => c.text === 'source C:/ext/debug/p3_gdb.py'));
  assert.ok(!g.setupCommands.some((c) => /__pas/.test(c.text)));
  assert.strictEqual(lib.backendConfig('lldb-dap', {}, ctx).type, 'lldb-dap');
});

test('static files are valid JSON and referenced files exist', () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));
  const c = pkg.contributes;
  const files = [pkg.main, ...c.languages.map((l) => l.configuration), ...c.grammars.map((g) => g.path), ...c.snippets.map((s) => s.path), ...c.jsonValidation.map((j) => j.url)];
  for (const f of files) {
    const p = path.join(root, f);
    assert.ok(fs.existsSync(p), f);
    if (f.endsWith('.json')) JSON.parse(fs.readFileSync(p, 'utf8'));
  }
  for (const f of ['debug/p3_lldb.py', 'debug/p3_gdb.py']) assert.ok(fs.existsSync(path.join(root, f)), f);
  const cmds = c.commands.map((x) => x.command);
  for (const id of ['p3.newProject', 'p3.build', 'p3.check', 'p3.run', 'p3.inspectIR', 'p3.inspectAsm']) assert.ok(cmds.includes(id), id);
});

test('grammar regexes compile and the schema lists every project key', () => {
  const g = JSON.parse(fs.readFileSync(path.join(root, 'syntaxes/p3.tmLanguage.json'), 'utf8'));
  const walk = (o) => {
    if (Array.isArray(o)) return o.forEach(walk);
    if (o && typeof o === 'object') for (const [k, v] of Object.entries(o)) {
      if (['match', 'begin', 'end'].includes(k)) new RegExp(v.replace(/\(\?i\)/g, ''));
      else walk(v);
    }
  };
  walk(g.repository);
  const s = JSON.parse(fs.readFileSync(path.join(root, 'schemas/p3.schema.json'), 'utf8'));
  for (const k of ['name', 'main', 'output', 'mode', 'optimize', 'debug', 'unitPaths', 'defines', 'libraries', 'generators', 'warnings', 'checks', 'safety', 'tasks']) assert.ok(s.properties[k], k);
  assert.strictEqual(s.additionalProperties, false);
});

console.log(n + ' tests passed');
