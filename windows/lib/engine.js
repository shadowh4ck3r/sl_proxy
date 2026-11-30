'use strict';
// Runs sing-box.exe (the same core v1.11.15 the iOS/Mac apps embed) as a child process, waits for
// its loopback listener, relays its log and its live traffic numbers.

const fs = require('fs');
const net = require('net');
const http = require('http');
const path = require('path');
const { spawn, execFile } = require('child_process');
const { EventEmitter } = require('events');
const { CLASH_ADDRESS } = require('./singbox-config');

const ANSI = /\x1b\[[0-9;]*m/g;
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function probe(port, timeout = 300) {
  return new Promise((resolve) => {
    const socket = net.connect({ host: '127.0.0.1', port });
    const done = (ok) => { socket.destroy(); resolve(ok); };
    socket.setTimeout(timeout, () => done(false));
    socket.once('connect', () => done(true));
    socket.once('error', () => done(false));
  });
}

class Engine extends EventEmitter {
  constructor({ binaryPath, workDir }) {
    super();
    this.binaryPath = binaryPath;
    this.workDir = workDir;
    this.child = null;
    this.starting = false;
    this.expectedStop = false;
    this.recent = [];
    this.trafficActive = false;
    this.trafficRequest = null;
  }

  get running() { return this.child !== null; }

  #log(line) {
    const clean = line.replace(ANSI, '').trimEnd();
    if (!clean) return;
    this.recent.push(clean);
    if (this.recent.length > 300) this.recent.shift();
    this.emit('log', clean);
  }

  #pipeLines(stream) {
    let pending = '';
    stream.setEncoding('utf8');
    stream.on('data', (chunk) => {
      pending += chunk;
      let index;
      while ((index = pending.indexOf('\n')) >= 0) {
        this.#log(pending.slice(0, index));
        pending = pending.slice(index + 1);
      }
    });
  }

  #check(configPath) {
    return new Promise((resolve, reject) => {
      execFile(this.binaryPath, ['check', '-c', configPath], { windowsHide: true, timeout: 15000 }, (error, stdout, stderr) => {
        if (!error) { resolve(); return; }
        const text = String(stderr || stdout || error.message).replace(ANSI, '').trim().split('\n').slice(-3).join(' ');
        reject(new Error(`The engine rejected the configuration: ${text}`));
      });
    });
  }

  #failureText() {
    const joined = this.recent.slice(-12).join('\n').toLowerCase();
    if (joined.includes('address already in use') || joined.includes('only one usage of each socket')) {
      return 'The local proxy port is already in use. Change it in Settings, or close the program that uses it.';
    }
    const fatal = [...this.recent].reverse().find((line) => /fatal|error/i.test(line));
    return `The engine could not start${fatal ? `: ${fatal}` : '. Open Logs for details.'}`;
  }

  async start(config, port) {
    if (this.child) throw new Error('The engine is already running.');
    if (!fs.existsSync(this.binaryPath)) {
      throw new Error('The sing-box engine file is missing from this install. Reinstall the app.');
    }
    if (await probe(port)) {
      throw new Error(`Port ${port} is already in use. Change the local proxy port in Settings.`);
    }
    fs.mkdirSync(this.workDir, { recursive: true });
    const configPath = path.join(this.workDir, 'config.json');
    fs.writeFileSync(configPath, JSON.stringify(config, null, 2), { mode: 0o600 });
    await this.#check(configPath);

    this.recent = [];
    this.starting = true;
    this.expectedStop = false;
    let exited = false;
    const child = spawn(this.binaryPath, ['run', '-c', configPath, '-D', this.workDir], {
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    this.child = child;
    this.#pipeLines(child.stdout);
    this.#pipeLines(child.stderr);
    child.on('error', (error) => this.#log(`spawn error: ${error.message}`));
    child.on('exit', (code, signal) => {
      exited = true;
      this.child = null;
      this.#stopTraffic();
      this.emit('exit', { code, signal, expected: this.expectedStop || this.starting });
    });

    try {
      const deadline = Date.now() + 10000;
      for (;;) {
        if (exited) throw new Error(this.#failureText());
        if (await probe(port)) break;
        if (Date.now() > deadline) throw new Error('The engine did not start in time. Open Logs for details.');
        await sleep(150);
      }
    } catch (error) {
      this.starting = false;
      await this.stop();
      throw error;
    }
    this.starting = false;
    this.#startTraffic();
  }

  async stop() {
    const child = this.child;
    if (!child) return;
    this.expectedStop = true;
    await new Promise((resolve) => {
      const timer = setTimeout(() => { try { child.kill('SIGKILL'); } catch { /* gone */ } }, 3000);
      child.once('exit', () => { clearTimeout(timer); resolve(); });
      try { child.kill(); } catch { clearTimeout(timer); resolve(); }
    });
  }

  /** For app quit. */
  killSync() {
    this.expectedStop = true;
    try { this.child?.kill(); } catch { /* gone */ }
  }

  #startTraffic() {
    const [host, port] = CLASH_ADDRESS.split(':');
    this.trafficActive = true;
    const retry = () => { if (this.trafficActive) setTimeout(connect, 1000); };
    const connect = () => {
      if (!this.trafficActive) return;
      const request = http.get({ host, port: Number(port), path: '/traffic' }, (response) => {
        let buffer = '';
        response.setEncoding('utf8');
        response.on('data', (chunk) => {
          buffer += chunk;
          let index;
          while ((index = buffer.indexOf('\n')) >= 0) {
            const line = buffer.slice(0, index).trim();
            buffer = buffer.slice(index + 1);
            if (!line) continue;
            try {
              const sample = JSON.parse(line);
              this.emit('traffic', { up: Number(sample.up) || 0, down: Number(sample.down) || 0 });
            } catch { /* partial line */ }
          }
        });
        response.on('end', retry);
        response.on('error', retry);
      });
      request.on('error', retry);
      this.trafficRequest = request;
    };
    connect();
  }

  #stopTraffic() {
    this.trafficActive = false;
    try { this.trafficRequest?.destroy(); } catch { /* closed */ }
  }
}

module.exports = { Engine, probe };
