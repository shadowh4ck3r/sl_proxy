'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { SystemProxy, parseRegQuery, KEY } = require('../lib/sysproxy');

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'slproxy-'));

const SAMPLE = `
HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings
    ProxyServer    REG_SZ    proxy.corp.local:8080

`;

test('parseRegQuery reads value and type, and returns null when absent', () => {
  assert.deepEqual(parseRegQuery(SAMPLE, 'ProxyServer'), { type: 'REG_SZ', value: 'proxy.corp.local:8080' });
  assert.equal(parseRegQuery(SAMPLE, 'ProxyEnable'), null);
  assert.deepEqual(parseRegQuery('    ProxyEnable    REG_DWORD    0x1\r\n', 'ProxyEnable'), { type: 'REG_DWORD', value: '0x1' });
});

function fakeRegistry(initial) {
  const values = { ...initial };
  const calls = [];
  const run = async (file, args) => {
    calls.push([file, ...args]);
    if (file === 'reg.exe' && args[0] === 'query') {
      const name = args[3];
      if (!(name in values)) throw new Error('not found');
      return `\n${KEY}\n    ${name}    ${values[name].type}    ${values[name].value}\n`;
    }
    // reg add KEY /v NAME /t TYPE /d DATA /f   |   reg delete KEY /v NAME /f
    if (file === 'reg.exe' && args[0] === 'add') values[args[3]] = { type: args[5], value: args[7] };
    if (file === 'reg.exe' && args[0] === 'delete') delete values[args[3]];
    return '';
  };
  return { values, calls, run, runSync: (f, a) => { calls.push([f, ...a]); return ''; } };
}

test('enable saves the old values, sets ours, restore puts the old ones back', async () => {
  const dir = tmp();
  const registry = fakeRegistry({ ProxyEnable: { type: 'REG_DWORD', value: '0x0' }, ProxyOverride: { type: 'REG_SZ', value: '*.corp.local' } });
  const proxy = new SystemProxy(path.join(dir, 'backup.json'), { platform: 'win32', run: registry.run, runSync: registry.runSync });

  await proxy.enable('127.0.0.1:20080');
  assert.equal(registry.values.ProxyServer.value, '127.0.0.1:20080');
  assert.equal(registry.values.ProxyEnable.value, '1');
  assert.ok(registry.values.ProxyOverride.value.includes('192.168.*'));
  assert.equal(proxy.hasBackup, true);

  // enabling again (port change) must not overwrite the saved originals
  await proxy.enable('127.0.0.1:20081');
  await proxy.disable();
  assert.equal(proxy.hasBackup, false);
  assert.equal(registry.values.ProxyEnable.value, '0');             // was 0x0 -> 0
  assert.equal('ProxyServer' in registry.values, false);             // did not exist -> deleted
  assert.equal(registry.values.ProxyOverride.value, '*.corp.local'); // restored
  assert.ok(registry.calls.some((c) => c[0] === 'powershell.exe'));  // WinINET told to reload
});

test('disableSync restores without async work (used at app quit)', async () => {
  const dir = tmp();
  const registry = fakeRegistry({});
  const sync = [];
  const proxy = new SystemProxy(path.join(dir, 'backup.json'), { platform: 'win32', run: registry.run, runSync: (f, a) => { sync.push([f, ...a]); return ''; } });
  await proxy.enable('127.0.0.1:20080');
  proxy.disableSync();
  assert.equal(proxy.hasBackup, false);
  assert.ok(sync.some((c) => c[0] === 'reg.exe' && c.includes('ProxyEnable') && c.includes('0')));
});

test('on other platforms every call is a no-op', async () => {
  const proxy = new SystemProxy(path.join(tmp(), 'b.json'), { platform: 'darwin', run: async () => { throw new Error('must not run'); }, runSync: () => { throw new Error('must not run'); } });
  await proxy.enable('127.0.0.1:1');
  await proxy.disable();
  proxy.disableSync();
  assert.equal(proxy.supported, false);
});
