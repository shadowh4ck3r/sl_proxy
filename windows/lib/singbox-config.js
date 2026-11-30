'use strict';
// sing-box 1.11 configuration for one SOCKS5 server. Mirrors SingBoxConfigBuilder.swift
// (user-space build): an HTTP+SOCKS5 "mixed" inbound on loopback, DNS that never depends on the
// proxy being up, and `resolve` before forwarding so the user's Remote DNS answers, not the
// upstream server's resolver.

const net = require('net');

const CLASH_ADDRESS = '127.0.0.1:19090'; // stats API, loopback only (not 9090: Clash uses it)

/** Trim; "System"/"local" -> local; keep URLs; bare IP/host -> udp://. */
function legacyDNSAddress(raw, fallback) {
  const value = String(raw ?? '').trim();
  if (!value) return fallback;
  const lowered = value.toLowerCase();
  if (lowered === 'local' || lowered === 'system') return 'local';
  if (value.includes('://')) return value;
  if (net.isIPv6(value)) return `udp://[${value}]`;
  return `udp://${value}`;
}

/** True when the DNS address needs no other server to resolve its own host name. */
function addressNeedsNoResolver(address) {
  const lowered = address.toLowerCase();
  if (lowered === 'local' || lowered.startsWith('dhcp://') || lowered.startsWith('rcode://')) return true;
  let host = address;
  const scheme = host.indexOf('://');
  if (scheme >= 0) host = host.slice(scheme + 3);
  const slash = host.indexOf('/');
  if (slash >= 0) host = host.slice(0, slash);
  if (host.startsWith('[')) host = host.slice(1, host.indexOf(']'));
  else if (host.includes(':') && net.isIPv6(host) === false) host = host.slice(0, host.lastIndexOf(':'));
  return net.isIP(host) !== 0;
}

function socksOutbound(node) {
  const out = { type: 'socks', tag: 'proxy', server: node.host, server_port: Number(node.port), version: '5' };
  if (node.username) out.username = node.username;
  if (node.password) out.password = node.password;
  return out;
}

function buildDNS(settings, node) {
  const remoteAddress = legacyDNSAddress(settings.remoteDNS, 'https://1.1.1.1/dns-query');
  const localAddress = legacyDNSAddress(settings.localDNS, 'local');

  // `remote` is dialled DIRECT (see the long note in SingBoxConfigBuilder.swift: tunnelling it
  // causes "DNS query loopback in transport[remote]").
  const remote = { tag: 'remote', address: remoteAddress, detour: 'direct' };
  const local = { tag: 'local', address: localAddress };
  if (localAddress !== 'local') local.detour = 'direct';

  const servers = [];
  if (!addressNeedsNoResolver(remoteAddress)) remote.address_resolver = 'local';
  if (!addressNeedsNoResolver(localAddress)) {
    servers.push({ tag: 'bootstrap', address: 'udp://1.1.1.1', detour: 'direct' });
    local.address_resolver = 'bootstrap';
  }
  servers.push(remote, local, { tag: 'system', address: 'local' });

  const rules = [];
  const host = String(node.host || '').trim().toLowerCase();
  if (host && net.isIP(host) === 0) rules.push({ domain: [host], server: 'system' });
  rules.push({ outbound: 'any', server: 'system' });

  return {
    servers,
    rules,
    final: settings.routingMode === 'direct' ? 'local' : 'remote',
    strategy: 'ipv4_only',
    independent_cache: true,
  };
}

function buildRoute(settings) {
  const rules = [];
  if (settings.sniffing) rules.push({ action: 'sniff' });
  rules.push({ protocol: 'dns', action: 'hijack-dns' });
  if (settings.routingMode !== 'direct') {
    rules.push({ action: 'resolve', server: 'remote', strategy: 'ipv4_only' });
  }
  if (settings.bypassLAN) rules.push({ ip_is_private: true, outbound: 'direct' });
  if (settings.routingMode === 'rule' && settings.directDomains.length > 0) {
    rules.push({ domain_suffix: settings.directDomains, outbound: 'direct' });
  }
  return {
    rules,
    final: settings.routingMode === 'direct' ? 'direct' : 'proxy',
    auto_detect_interface: true,
  };
}

function buildConfig(node, settings) {
  if (!node) throw new Error('No server selected.');
  return {
    log: { level: 'info', timestamp: true },
    dns: buildDNS(settings, node),
    inbounds: [{ type: 'mixed', tag: 'mixed-in', listen: '127.0.0.1', listen_port: settings.port }],
    outbounds: [socksOutbound(node), { type: 'direct', tag: 'direct' }],
    route: buildRoute(settings),
    experimental: { clash_api: { external_controller: CLASH_ADDRESS } },
  };
}

module.exports = { CLASH_ADDRESS, legacyDNSAddress, addressNeedsNoResolver, buildConfig };
