'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { buildUrl, createClient, API_BASE } = require('../lib/sl-api');

const reply = (status, body) => ({ status, ok: status >= 200 && status < 300, text: async () => (typeof body === 'string' ? body : JSON.stringify(body)) });

test('buildUrl is https, keeps the API path and drops empty query values', () => {
  const url = buildUrl('proxies', { page: 2, q: '', country: 'US', zip: undefined });
  assert.equal(url.protocol, 'https:');
  assert.equal(url.origin + url.pathname, `${API_BASE}proxies`);
  assert.equal(url.search, '?page=2&country=US');
});

test('authenticated calls send both token headers; login sends none', async () => {
  const seen = [];
  const client = createClient({ getToken: () => 'tok', fetchImpl: async (url, init) => { seen.push({ url: String(url), init }); return reply(200, { ok: 1 }); } });
  await client.get('user/balance');
  assert.equal(seen[0].init.headers.Authorization, 'Bearer tok');
  assert.equal(seen[0].init.headers['X-SL-Token'], 'tok');
  await client.post('auth/login', { username: 'a', password: 'b' }, { authenticated: false });
  assert.equal(seen[1].init.headers.Authorization, undefined);
  assert.equal(seen[1].init.headers['Content-Type'], 'application/json');
  assert.deepEqual(JSON.parse(seen[1].init.body), { username: 'a', password: 'b' });
});

test('no token means unauthorized without any request', async () => {
  let called = false;
  const client = createClient({ getToken: () => null, fetchImpl: async () => { called = true; return reply(200, {}); } });
  await assert.rejects(client.get('user/balance'), (e) => e.kind === 'unauthorized');
  assert.equal(called, false);
});

test('401 -> unauthorized, server message surfaced, network and decoding errors mapped', async () => {
  const make = (response) => createClient({ getToken: () => 't', fetchImpl: async () => { if (response instanceof Error) throw response; return response; } });
  await assert.rejects(make(reply(401, {})).get('x'), (e) => e.kind === 'unauthorized');
  await assert.rejects(make(reply(402, { message: 'Insufficient balance' })).post('proxies/purchase', {}), (e) => e.kind === 'server' && e.message === 'Insufficient balance' && e.status === 402);
  await assert.rejects(make(reply(500, 'oops')).get('x'), (e) => e.kind === 'server' && /HTTP 500/.test(e.message));
  await assert.rejects(make(new Error('ECONNRESET')).get('x'), (e) => e.kind === 'network');
  await assert.rejects(make(reply(200, 'not json')).get('x'), (e) => e.kind === 'decoding');
});

test('a 401 on login is a server error (wrong password), not "log in again"', async () => {
  const client = createClient({ getToken: () => null, fetchImpl: async () => reply(401, { message: 'Invalid username or password.' }) });
  await assert.rejects(client.post('auth/login', {}, { authenticated: false }), (e) => e.kind === 'server' && e.message === 'Invalid username or password.');
});
