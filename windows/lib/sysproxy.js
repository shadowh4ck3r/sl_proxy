'use strict';
// Windows system proxy (the one Edge, Chrome and most apps follow). Writes the per-user Internet
// Settings registry values, so it needs NO administrator rights, then tells WinINET to reload.
// The previous values are saved first and restored on disconnect, on quit, and at the next start
// if the app was killed while connected.

const fs = require('fs');
const path = require('path');
const childProcess = require('child_process');

const KEY = 'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings';
const NAMES = ['ProxyEnable', 'ProxyServer', 'ProxyOverride'];
const OVERRIDE = 'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;'
  + '172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>';

const NOTIFY_SCRIPT = [
  '$sig = \'[DllImport("wininet.dll")] public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);\'',
  '$w = Add-Type -MemberDefinition $sig -Name WinInet -Namespace SLProxy -PassThru',
  '$w::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null', // SETTINGS_CHANGED
  '$w::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null', // REFRESH
].join('; ');

/** Parses `reg query KEY /v NAME` output into { type, value } or null. */
function parseRegQuery(stdout, name) {
  const pattern = new RegExp(`^\\s+${name}\\s+(REG_[A-Z_]+)\\s*(.*)$`, 'im');
  const match = String(stdout).match(pattern);
  return match ? { type: match[1], value: match[2].trim() } : null;
}

class SystemProxy {
  /** @param {string} backupFile  @param {{run?:Function, runSync?:Function, platform?:string}} [io] */
  constructor(backupFile, io = {}) {
    this.backupFile = backupFile;
    this.platform = io.platform || process.platform;
    this.run = io.run || ((file, args) => new Promise((resolve, reject) => {
      childProcess.execFile(file, args, { windowsHide: true, timeout: 15000 }, (error, stdout, stderr) => {
        if (error) reject(Object.assign(error, { stdout, stderr })); else resolve(String(stdout));
      });
    }));
    this.runSync = io.runSync || ((file, args) => String(childProcess.execFileSync(file, args, { windowsHide: true, timeout: 15000 })));
  }

  get supported() { return this.platform === 'win32'; }

  get hasBackup() { return fs.existsSync(this.backupFile); }

  async #query(name) {
    try { return parseRegQuery(await this.run('reg.exe', ['query', KEY, '/v', name]), name); } catch { return null; }
  }

  async enable(hostPort) {
    if (!this.supported) return;
    if (!this.hasBackup) {
      const snapshot = {};
      for (const name of NAMES) snapshot[name] = await this.#query(name);
      fs.mkdirSync(path.dirname(this.backupFile), { recursive: true });
      fs.writeFileSync(this.backupFile, JSON.stringify(snapshot));
    }
    await this.run('reg.exe', ['add', KEY, '/v', 'ProxyServer', '/t', 'REG_SZ', '/d', hostPort, '/f']);
    await this.run('reg.exe', ['add', KEY, '/v', 'ProxyOverride', '/t', 'REG_SZ', '/d', OVERRIDE, '/f']);
    await this.run('reg.exe', ['add', KEY, '/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '1', '/f']);
    await this.#notify();
  }

  /** Commands that put the saved values back (shared by async and sync restore). */
  #restoreCommands() {
    let snapshot;
    try { snapshot = JSON.parse(fs.readFileSync(this.backupFile, 'utf8')); } catch { snapshot = null; }
    const commands = [];
    if (!snapshot) {
      commands.push(['add', KEY, '/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '0', '/f']);
      return commands;
    }
    for (const name of NAMES) {
      const saved = snapshot[name];
      if (!saved) {
        commands.push(name === 'ProxyEnable'
          ? ['add', KEY, '/v', name, '/t', 'REG_DWORD', '/d', '0', '/f']
          : ['delete', KEY, '/v', name, '/f']);
      } else if (saved.type === 'REG_DWORD') {
        commands.push(['add', KEY, '/v', name, '/t', 'REG_DWORD', '/d', String(Number.parseInt(saved.value, 16) || 0), '/f']);
      } else {
        commands.push(['add', KEY, '/v', name, '/t', saved.type, '/d', saved.value, '/f']);
      }
    }
    return commands;
  }

  async disable() {
    if (!this.supported || !this.hasBackup) return;
    for (const args of this.#restoreCommands()) {
      try { await this.run('reg.exe', args); } catch { /* value may not exist */ }
    }
    fs.rmSync(this.backupFile, { force: true });
    await this.#notify();
  }

  /** For app quit: must finish before the process exits. */
  disableSync() {
    if (!this.supported || !this.hasBackup) return;
    for (const args of this.#restoreCommands()) {
      try { this.runSync('reg.exe', args); } catch { /* value may not exist */ }
    }
    fs.rmSync(this.backupFile, { force: true });
    try { this.runSync('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', NOTIFY_SCRIPT]); } catch { /* best effort */ }
  }

  async #notify() {
    try { await this.run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', NOTIFY_SCRIPT]); } catch { /* settings still apply to new processes */ }
  }
}

module.exports = { SystemProxy, parseRegQuery, KEY, OVERRIDE };
