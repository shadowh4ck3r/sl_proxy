'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { legacyDNSAddress, addressNeedsNoResolver, buildConfig } = require('../lib/singbox-config');
const { DEFAULT_SETTINGS, sanitizeSettings } = require('../lib/store');

const node = { host: 'gl.example.net', port: 1080, username: 'user', password: 'pw' };
const settings = (patch = {}) => sanitizeSettings(patch, DEFAULT_SETTINGS);

test('legacyDNSAddress normalises like the Swift builder', () => {
  assert.equal(legacyDNSAddress('', 'fallback'), 'fallback');
  assert.equal(legacyDNSAddress('  System ', 'x'), 'local');
  assert.equal(legacyDNSAddress('LOCAL', 'x'), 'local');
  assert.equal(legacyDNSAddress('https://dns.google/dns-query', 'x'), 'https://dns.google/dns-query');
  assert.equal(legacyDNSAddress('8.8.8.8', 'x'), 'udp://8.8.8.8');
  assert.equal(legacyDNSAddress('2001:4860:4860::8888', 'x'), 'udp://[2001:4860:4860::8888]');
});

test('addressNeedsNoResolver', () => {
  for (const a of ['local', 'https://8.8.8.8/dns-query', 'udp://1.1.1.1', 'udp://8.8.8.8:53', 'udp://[2001:4860:4860::8888]', 'rcode://success']) {
    assert.equal(addressNeedsNoResolver(a), true, a);
  }
  for (const a of ['https://dns.google/dns-query', 'tls://dns.google', 'https://cloudflare-dns.com/dns-query']) {
    assert.equal(addressNeedsNoResolver(a), false, a);
  }
});

test('default config: mixed inbound on loopback, SOCKS5 outbound with credentials', () => {
  const config = buildConfig(node, settings());
  assert.deepEqual(config.inbounds, [{ type: 'mixed', tag: 'mixed-in', listen: '127.0.0.1', listen_port: 20080 }]);
  const proxy = config.outbounds.find((o) => o.tag === 'proxy');
  assert.deepEqual(proxy, { type: 'socks', tag: 'proxy', server: 'gl.example.net', server_port: 1080, version: '5', username: 'user', password: 'pw' });
  assert.ok(config.outbounds.some((o) => o.type === 'direct' && o.tag === 'direct'));
  assert.equal(config.route.final, 'proxy');
  assert.equal(config.dns.final, 'remote');
  assert.equal(config.experimental.clash_api.external_controller, '127.0.0.1:19090');
});

test('route order: sniff, hijack-dns, resolve, LAN bypass', () => {
  const rules = buildConfig(node, settings()).route.rules;
  assert.deepEqual(rules.map((r) => r.action || (r.ip_is_private ? 'private' : '')), ['sniff', 'hijack-dns', 'resolve', 'private']);
  assert.equal(rules.find((r) => r.action === 'resolve').server, 'remote');
});

test('direct mode: no resolve, direct final, local DNS final', () => {
  const config = buildConfig(node, settings({ routingMode: 'direct' }));
  assert.equal(config.route.final, 'direct');
  assert.equal(config.dns.final, 'local');
  assert.equal(config.route.rules.some((r) => r.action === 'resolve'), false);
});

test('direct domains apply only in rule mode', () => {
  const rule = buildConfig(node, settings({ directDomains: 'MyBank.com\n*.example.org' })).route.rules;
  assert.deepEqual(rule.find((r) => r.domain_suffix).domain_suffix, ['mybank.com', 'example.org']);
  const global = buildConfig(node, settings({ routingMode: 'global', directDomains: ['mybank.com'] })).route.rules;
  assert.equal(global.some((r) => r.domain_suffix), false);
});

test('DNS: remote dials direct; hostname-based DoH gets a resolver, IP-based does not', () => {
  const byHostname = buildConfig(node, settings({ remoteDNS: 'https://dns.google/dns-query' })).dns;
  const remote = byHostname.servers.find((s) => s.tag === 'remote');
  assert.equal(remote.detour, 'direct');
  assert.equal(remote.address_resolver, 'local');
  const byIp = buildConfig(node, settings()).dns.servers.find((s) => s.tag === 'remote');
  assert.equal(byIp.address_resolver, undefined);
});

test('DNS: proxy host name resolved by the system resolver, and a bootstrap exists for a named local DNS', () => {
  const dns = buildConfig(node, settings({ localDNS: 'dns.quad9.net' })).dns;
  assert.deepEqual(dns.rules[0], { domain: ['gl.example.net'], server: 'system' });
  assert.deepEqual(dns.rules[1], { outbound: 'any', server: 'system' });
  assert.ok(dns.servers.some((s) => s.tag === 'bootstrap'));
  assert.equal(dns.servers.find((s) => s.tag === 'local').address_resolver, 'bootstrap');
  const ipNode = buildConfig({ ...node, host: '203.0.113.9' }, settings()).dns;
  assert.equal(ipNode.rules.length, 1); // an IP needs no resolution rule
});

test('credentials are omitted when empty; no server throws', () => {
  const open = buildConfig({ host: 'h', port: 1080 }, settings()).outbounds[0];
  assert.equal('username' in open, false);
  assert.equal('password' in open, false);
  assert.throws(() => buildConfig(null, settings()), /No server selected/);
});

test('the config is plain JSON', () => {
  const config = buildConfig(node, settings());
  assert.deepEqual(JSON.parse(JSON.stringify(config)), config);
});
