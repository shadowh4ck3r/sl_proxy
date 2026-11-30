'use strict';
// Drives lib/engine.js with a stand-in "sing-box" (a Node script). Skipped on Windows because the
// stand-in relies on a shebang; the real engine is exercised by the packaged app.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const net = require('net');
const os = require('os');
const path = require('path');
const { Engine } = require('../lib/engine');

const SKIP = process.platform === 'win32';

const FAKE = `#!/usr/bin/env node
const fs = require('fs'); const net = require('net'); const http = require('http');
const [cmd, , cfgPath] = process.argv.slice(2);
const cfg = JSON.parse(fs.readFileSync(cfgPath, 'utf8'));
if (cmd === 'check') { if (cfg.bad) { console.error('FATAL decode config: bad'); process.exit(1); } process.exit(0); }
const port = cfg.inbounds[0].listen_port;
const server = net.createServer((s) => s.end());
server.on('error', () => { console.error('FATAL[0000] start service: listen tcp 127.0.0.1:' + port + ': bind: address already in use'); process.exit(1); });
server.listen(port, '127.0.0.1', () => console.log('INFO started'));
http.createServer((req, res) => { res.writeHead(200); setInterval(() => res.write(JSON.stringify({ up: 5, down: 9 }) + '\\n'), 100); }).listen(19090, '127.0.0.1');
process.on('SIGTERM', () => process.exit(0));
`;

function setup() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sleng-'));
  const binary = path.join(dir, 'fake-sing-box');
  fs.writeFileSync(binary, FAKE, { mode: 0o755 });
  return { dir, engine: new Engine({ binaryPath: binary, workDir: path.join(dir, 'run') }) };
}
const config = (port, extra = {}) => ({ inbounds: [{ listen_port: port }], ...extra });
const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });
const once = (emitter, event, ms = 4000) => new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Error(`timeout waiting for ${event}`)), ms);
  emitter.once(event, (value) => { clearTimeout(timer); resolve(value); });
});

test('start -> running, log and traffic arrive, stop is an expected exit', { skip: SKIP }, async () => {
  const { engine } = setup();
  const port = await freePort();
  const logs = [];
  engine.on('log', (line) => logs.push(line));
  const traffic = once(engine, 'traffic');
  await engine.start(config(port), port);
  assert.equal(engine.running, true);
  assert.deepEqual(await traffic, { up: 5, down: 9 });
  assert.ok(logs.some((line) => line.includes('INFO started')));
  const exit = once(engine, 'exit');
  await engine.stop();
  assert.equal((await exit).expected, true);
  assert.equal(engine.running, false);
});

test('a port that is already taken is reported before anything starts', { skip: SKIP }, async () => {
  const { engine } = setup();
  const blocker = net.createServer();
  await new Promise((resolve) => blocker.listen(0, '127.0.0.1', resolve));
  const { port } = blocker.address();
  await assert.rejects(engine.start(config(port), port), /already in use/);
  blocker.close();
});

test('a configuration the engine rejects is explained', { skip: SKIP }, async () => {
  const { engine } = setup();
  const port = await freePort();
  await assert.rejects(engine.start(config(port, { bad: true }), port), /rejected the configuration.*bad/);
  assert.equal(engine.running, false);
});

test('a missing engine file gives a clear message', async () => {
  const engine = new Engine({ binaryPath: path.join(os.tmpdir(), 'does-not-exist.exe'), workDir: path.join(os.tmpdir(), 'x') });
  await assert.rejects(engine.start(config(20080), 20080), /missing/);
});

test('an engine that dies on its own is reported as unexpected', { skip: SKIP }, async () => {
  const { engine } = setup();
  const port = await freePort();
  await engine.start(config(port), port);
  const exit = once(engine, 'exit');
  process.kill(engine.child.pid, 'SIGKILL');
  assert.equal((await exit).expected, false);
  assert.equal(engine.running, false);
});
