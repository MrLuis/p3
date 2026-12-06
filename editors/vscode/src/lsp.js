'use strict';
// The client of p3-lsp (localdocs/lsp-plan.md): the compiler's analysis of the
// editor's text, live. Off by default (p3.lsp.enabled) while it is new; when it
// runs, the check on save is not needed (extension.js asks lspActive()).
const vscode = require('vscode');

let client;

function lspActive() { return !!client; }

async function stopLsp() {
  const c = client;
  client = undefined;
  if (c) await c.stop();
}

async function startLsp(context, out) {
  const cfg = vscode.workspace.getConfiguration('p3');
  if (!cfg.get('lsp.enabled') || client) return;
  const { LanguageClient } = require('vscode-languageclient/node');
  const command = cfg.get('lsp.path') || 'p3-lsp';
  const args = [];
  const serverOptions = { run: { command, args }, debug: { command, args } };
  const clientOptions = {
    documentSelector: [{ scheme: 'file', language: 'p3' }],
    outputChannel: out,
    initializationOptions: { defaultMode: cfg.get('lsp.defaultMode') || 'objfpc' },
  };
  const c = new LanguageClient('p3', 'P3 Language Server', serverOptions, clientOptions);
  client = c;
  try {
    await c.start();
    out.appendLine('p3-lsp started');
  } catch (e) {
    client = undefined;
    vscode.window.showErrorMessage('P3: cannot start ' + command + ' (' + (e && e.message) + '); set "p3.lsp.path", or turn off "p3.lsp.enabled".');
  }
}

module.exports = { startLsp, stopLsp, lspActive };
