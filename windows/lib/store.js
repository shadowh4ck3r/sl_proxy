'use strict';
// Settings, saved servers and the login token. Files live in the user's app-data folder.
// The token is encrypted with Windows DPAPI (Electron safeStorage); the password is never stored.

const fs = require('fs');
const path = require('path');
const { randomUUID } = require('crypto');

const DEFAULT_SETTINGS = {
  port: 20080,
  routingMode: 'rule', // 'rule' | 'global' | 'direct'
  bypassLAN: true,
  sniffing: true,
  setSystemProxy: true,
  remoteDNS: 'https://1.1.1.1/dns-query',
  localDNS: 'local',
  directDomains: [], // Rule mode: these suffixes skip the proxy
};

const ROUTING_MODES = ['rule', 'global', 'direct'];

function sanitizeSettings(input, base = DEFAULT_SETTINGS) {
  const out = { ...base, ...input };
  const port = Number.parseInt(out.port, 10);
  out.port = Number.isInteger(port) && port >= 1024 && port <= 65535 ? port : DEFAULT_SETTINGS.port;
  if (!ROUTING_MODES.includes(out.routingMode)) out.routingMode = DEFAULT_SETTINGS.routingMode;
  for (const key of ['bypassLAN', 'sniffing', 'setSystemProxy']) out[key] = Boolean(out[key]);
  for (const key of ['remoteDNS', 'localDNS']) out[key] = String(out[key] ?? '').trim();
  const domains = Array.isArray(out.directDomains)
    ? out.directDomains
    : String(out.directDomains || '').split(/[\n,]+/);
  out.directDomains = [...new Set(domains.map((d) => String(d).trim().toLowerCase().replace(/^\*?\./, '')).filter(Boolean))];
  return out;
}

class Store {
  /** @param {string} dir  @param {{available():boolean, encrypt(s:string):Buffer, decrypt(b:Buffer):string}} crypto */
  constructor(dir, crypto) {
    this.dir = dir;
    this.crypto = crypto;
    this.memoryToken = null; // used only when encryption is unavailable
    fs.mkdirSync(dir, { recursive: true });
    const saved = this.#read('data.json', {});
    this.settings = sanitizeSettings(saved.settings || {});
    this.nodes = Array.isArray(saved.nodes) ? saved.nodes : [];
    this.selectedId = saved.selectedId || null;
  }

  #read(name, fallback) {
    try { return JSON.parse(fs.readFileSync(path.join(this.dir, name), 'utf8')); } catch { return fallback; }
  }

  #write(name, value) {
    const file = path.join(this.dir, name);
    const temp = `${file}.tmp`;
    fs.writeFileSync(temp, JSON.stringify(value, null, 2), { mode: 0o600 });
    fs.renameSync(temp, file);
  }

  #saveData() {
    this.#write('data.json', { settings: this.settings, nodes: this.nodes, selectedId: this.selectedId });
  }

  // ---- settings
  setSettings(patch) {
    this.settings = sanitizeSettings(patch, this.settings);
    this.#saveData();
    return this.settings;
  }

  // ---- servers
  addPurchased(purchase, name) {
    const id = `sl-${purchase.username}`;
    const node = {
      id, name, source: 'sailorsloot', type: 'socks',
      host: purchase.host, port: Number(purchase.port),
      username: purchase.username, password: purchase.password,
      country: purchase.country || '', city: purchase.city || '', isp: purchase.isp || '',
      expiresAt: purchase.expires_at || null,
    };
    const index = this.nodes.findIndex((n) => n.id === id);
    if (index >= 0) this.nodes[index] = node; else this.nodes.push(node);
    this.#saveData();
    return node;
  }

  addManual({ name, host, port, username, password }) {
    const cleanHost = String(host || '').trim();
    const cleanPort = Number.parseInt(port, 10);
    if (!cleanHost) throw new Error('Enter the server address.');
    if (!Number.isInteger(cleanPort) || cleanPort < 1 || cleanPort > 65535) throw new Error('Enter a port between 1 and 65535.');
    const node = {
      id: randomUUID(), source: 'manual', type: 'socks',
      name: String(name || '').trim() || cleanHost,
      host: cleanHost, port: cleanPort,
      username: String(username || '').trim(), password: String(password || ''),
      expiresAt: null,
    };
    this.nodes.push(node);
    this.#saveData();
    return node;
  }

  removeNode(id) {
    this.nodes = this.nodes.filter((n) => n.id !== id);
    if (this.selectedId === id) this.selectedId = null;
    this.#saveData();
  }

  select(id) {
    if (!this.nodes.some((n) => n.id === id)) throw new Error('That server no longer exists.');
    this.selectedId = id;
    this.#saveData();
  }

  selectedNode() { return this.nodes.find((n) => n.id === this.selectedId) || null; }

  /** Node list for the UI: no passwords. */
  publicNodes() {
    return this.nodes.map(({ password, ...rest }) => rest);
  }

  // ---- account token
  setToken(token, username) {
    if (this.crypto.available()) {
      this.#write('account.json', { token: this.crypto.encrypt(token).toString('base64'), username });
      this.memoryToken = null;
    } else {
      this.memoryToken = token; // session only
      this.#write('account.json', { username });
    }
  }

  getToken() {
    if (this.memoryToken) return this.memoryToken;
    const saved = this.#read('account.json', {});
    if (!saved.token) return null;
    try { return this.crypto.decrypt(Buffer.from(saved.token, 'base64')); } catch { return null; }
  }

  getUsername() { return this.#read('account.json', {}).username || ''; }

  clearToken() {
    this.memoryToken = null;
    try { fs.rmSync(path.join(this.dir, 'account.json'), { force: true }); } catch { /* already gone */ }
  }
}

module.exports = { Store, DEFAULT_SETTINGS, sanitizeSettings };
