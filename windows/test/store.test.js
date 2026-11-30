'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { Store, sanitizeSettings, DEFAULT_SETTINGS } = require('../lib/store');

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'slstore-'));
const reversible = { available: () => true, encrypt: (s) => Buffer.from(`enc:${s}`), decrypt: (b) => b.toString().replace(/^enc:/, '') };
const none = { available: () => false, encrypt: () => { throw new Error('no'); }, decrypt: () => { throw new Error('no'); } };

test('sanitizeSettings clamps and normalises', () => {
  const s = sanitizeSettings({ port: '80', routingMode: 'weird', remoteDNS: '  x ', directDomains: 'A.com, *.b.org\n\n a.com' });
  assert.equal(s.port, DEFAULT_SETTINGS.port);
  assert.equal(s.routingMode, 'rule');
  assert.equal(s.remoteDNS, 'x');
  assert.deepEqual(s.directDomains, ['a.com', 'b.org']);
  assert.equal(sanitizeSettings({ port: '30000' }).port, 30000);
});

test('token is encrypted at rest and survives a restart', () => {
  const dir = tmp();
  const store = new Store(dir, reversible);
  store.setToken('secret-token', 'admin');
  const raw = fs.readFileSync(path.join(dir, 'account.json'), 'utf8');
  assert.equal(raw.includes('secret-token'), false);
  assert.equal(new Store(dir, reversible).getToken(), 'secret-token');
  assert.equal(new Store(dir, reversible).getUsername(), 'admin');
  store.clearToken();
  assert.equal(new Store(dir, reversible).getToken(), null);
});

test('without encryption the token stays in memory only', () => {
  const dir = tmp();
  const store = new Store(dir, none);
  store.setToken('t', 'u');
  assert.equal(store.getToken(), 't');
  assert.equal(new Store(dir, none).getToken(), null);
  assert.equal(fs.readFileSync(path.join(dir, 'account.json'), 'utf8').includes('"t"'), false);
});

test('purchased servers are saved once, selectable, and hide the password from the UI', () => {
  const store = new Store(tmp(), reversible);
  const purchase = { host: 'h.example', port: 1080, username: 'u1', password: 'p1', country: 'US', city: 'Austin', isp: 'X', expires_at: '2030-01-01T00:00:00Z' };
  const first = store.addPurchased(purchase, 'Austin');
  store.addPurchased({ ...purchase, password: 'p2' }, 'Austin');
  assert.equal(store.nodes.length, 1);
  assert.equal(store.nodes[0].password, 'p2');
  store.select(first.id);
  assert.equal(store.selectedNode().username, 'u1');
  assert.equal(store.publicNodes().some((n) => 'password' in n), false);
  assert.throws(() => store.select('nope'));
});

test('manual servers are validated; removing the selected one clears the selection', () => {
  const store = new Store(tmp(), reversible);
  assert.throws(() => store.addManual({ host: '', port: 1080 }), /address/);
  assert.throws(() => store.addManual({ host: 'h', port: 70000 }), /port/);
  const node = store.addManual({ host: 'h.example', port: '1080' });
  store.select(node.id);
  store.removeNode(node.id);
  assert.equal(store.selectedId, null);
});

test('settings persist across restarts', () => {
  const dir = tmp();
  new Store(dir, reversible).setSettings({ port: 25000, routingMode: 'global' });
  const again = new Store(dir, reversible);
  assert.equal(again.settings.port, 25000);
  assert.equal(again.settings.routingMode, 'global');
});
