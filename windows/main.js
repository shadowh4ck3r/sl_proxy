'use strict';
// SL_Proxy for Windows: Electron main process. Same idea as the iOS/Mac app: sing-box runs
// locally and serves HTTP + SOCKS5 on 127.0.0.1; Windows is pointed at it with the system proxy
// (no driver, no administrator rights). Account, market and purchases go to the SailorsLoot
// backend with the user's own login; nothing secret ships in this app.

const path = require('path');
const { app, BrowserWindow, ipcMain, safeStorage, shell, clipboard } = require('electron');
const { Store } = require('./lib/store');
const { Engine } = require('./lib/engine');
const { SystemProxy } = require('./lib/sysproxy');
const { buildConfig } = require('./lib/singbox-config');
const { createClient, DEVICE_LABEL } = require('./lib/sl-api');

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  run();
}

function run() {
  let win = null;
  let store;
  let engine;
  let sysproxy;
  let api;
  let lastHistory = [];
  let quitting = false;

  const status = { phase: 'idle', error: null, warning: null }; // phase: idle | starting | running | stopping
  const account = { loggedIn: false, username: '', balance: null, activeProxies: 0 };

  const send = (channel, payload) => {
    if (win && !win.isDestroyed()) win.webContents.send(channel, payload);
  };
  const snapshotStatus = () => ({
    ...status,
    nodeId: store.selectedId,
    port: store.settings.port,
    proxy: `127.0.0.1:${store.settings.port}`,
  });
  const setStatus = (patch) => {
    Object.assign(status, patch);
    send('status', snapshotStatus());
  };
  const publicAccount = () => ({ ...account });
  const publicPurchase = (p) => ({
    username: p.username, ip_masked: p.ip_masked, country: p.country, city: p.city,
    isp: p.isp, expires_at: p.expires_at,
  });

  // ---------------------------------------------------------------- engine control
  async function startEngine() {
    if (status.phase !== 'idle') return;
    const node = store.selectedNode();
    if (!node) throw new Error('Pick a server first: buy one in Proxies or add one in Configs.');
    if (node.expiresAt && new Date(node.expiresAt) <= new Date()) {
      throw new Error('That proxy has expired. Pick another server.');
    }
    setStatus({ phase: 'starting', error: null, warning: null });
    try {
      const { settings } = store;
      await engine.start(buildConfig(node, settings), settings.port);
      if (settings.setSystemProxy && sysproxy.supported) {
        try {
          await sysproxy.enable(`127.0.0.1:${settings.port}`);
        } catch {
          status.warning = `Connected, but Windows refused the system proxy setting. Set 127.0.0.1:${settings.port} by hand.`;
        }
      }
      setStatus({ phase: 'running' });
    } catch (error) {
      setStatus({ phase: 'idle', error: error.message });
      throw error;
    }
  }

  async function stopEngine() {
    if (status.phase === 'idle') return;
    setStatus({ phase: 'stopping' });
    await engine.stop();
    await sysproxy.disable();
    setStatus({ phase: 'idle', error: null, warning: null });
  }

  /** Start when idle; switch server (restart) when already running. */
  async function connectSelected() {
    if (status.phase === 'running') await stopEngine();
    await startEngine();
  }

  // ---------------------------------------------------------------- IPC handlers
  const SETTINGS_RESTART_KEYS = ['port', 'routingMode', 'bypassLAN', 'sniffing', 'remoteDNS', 'localDNS', 'directDomains', 'setSystemProxy'];

  const handlers = {
    'app.state': async () => ({
      account: publicAccount(),
      status: snapshotStatus(),
      settings: store.settings,
      nodes: store.publicNodes(),
      selectedId: store.selectedId,
      version: app.getVersion(),
    }),

    'account.login': async ({ identifier, password }) => {
      const reply = await api.post('auth/login', {
        username: String(identifier || '').trim(),
        password: String(password || ''),
        device: DEVICE_LABEL,
      }, { authenticated: false });
      store.setToken(reply.token, reply.username);
      Object.assign(account, { loggedIn: true, username: reply.username, balance: reply.balance });
      return publicAccount();
    },

    'account.logout': async () => {
      try { await api.post('auth/logout', {}); } catch { /* best effort, the token is wiped locally anyway */ }
      store.clearToken();
      Object.assign(account, { loggedIn: false, username: '', balance: null, activeProxies: 0 });
      lastHistory = [];
      return publicAccount();
    },

    'account.refresh': async () => {
      const reply = await api.get('user/balance');
      Object.assign(account, {
        balance: reply.balance,
        username: reply.username || account.username,
        activeProxies: reply.active_proxies || 0,
      });
      return publicAccount();
    },

    'market.list': async (q = {}) => api.get('proxies', {
      page: q.page || 1, per_page: 20, q: q.q, country: q.country, state: q.state, city: q.city, zip: q.zip, isp: q.isp,
    }),

    'market.filters': async (q = {}) => api.get('proxies/filters', { country: q.country, state: q.state }),

    'market.history': async () => {
      const reply = await api.get('proxies/history');
      lastHistory = reply.items || [];
      return lastHistory.map(publicPurchase); // credentials stay in this process
    },

    // The server checks the IP is live before charging, which can take about a minute.
    'market.buy': async ({ id, label }) => {
      const purchase = await api.post('proxies/purchase', { proxy_id: id }, { timeout: 120000 });
      if (typeof purchase.balance === 'number') account.balance = purchase.balance;
      const node = store.addPurchased(purchase, label || purchase.city || purchase.country || 'SailorsLoot proxy');
      store.select(node.id);
      send('account', publicAccount());
      await connectSelected();
      return { purchase: publicPurchase(purchase), account: publicAccount(), nodes: store.publicNodes(), selectedId: store.selectedId };
    },

    'market.connect': async ({ username }) => {
      const purchase = lastHistory.find((item) => item.username === username);
      if (!purchase) throw new Error('Reload the 24H list and try again.');
      if (new Date(purchase.expires_at) <= new Date()) throw new Error('That proxy has expired.');
      const node = store.addPurchased(purchase, purchase.city || purchase.country || 'SailorsLoot proxy');
      store.select(node.id);
      await connectSelected();
      return { nodes: store.publicNodes(), selectedId: store.selectedId };
    },

    'nodes.select': async ({ id }) => {
      store.select(id);
      if (status.phase === 'running') await connectSelected();
      return { nodes: store.publicNodes(), selectedId: store.selectedId };
    },

    'nodes.remove': async ({ id }) => {
      if (store.selectedId === id) await stopEngine();
      store.removeNode(id);
      return { nodes: store.publicNodes(), selectedId: store.selectedId };
    },

    'nodes.addManual': async (fields) => {
      const node = store.addManual(fields);
      if (!store.selectedId) store.select(node.id);
      return { nodes: store.publicNodes(), selectedId: store.selectedId };
    },

    'engine.toggle': async () => {
      if (status.phase === 'running') await stopEngine();
      else if (status.phase === 'idle') await startEngine();
      return snapshotStatus();
    },

    'settings.set': async (patch) => {
      const before = store.settings;
      const after = store.setSettings(patch);
      const changed = SETTINGS_RESTART_KEYS.some((key) => JSON.stringify(before[key]) !== JSON.stringify(after[key]));
      if (changed && status.phase === 'running') await connectSelected();
      send('status', snapshotStatus());
      return after;
    },

    'util.copy': async ({ text }) => { clipboard.writeText(String(text)); return true; },
    'util.open': async ({ url }) => {
      if (typeof url === 'string' && url.startsWith('https://')) await shell.openExternal(url);
      return true;
    },
    'util.logs': async () => engine.recent.slice(-200),
  };

  ipcMain.handle('sl:call', async (event, name, args) => {
    if (!win || event.sender !== win.webContents) return { ok: false, error: 'Blocked.' };
    const handler = handlers[name];
    if (!handler) return { ok: false, error: `Unknown call ${name}.` };
    try {
      return { ok: true, data: await handler(args || {}) };
    } catch (error) {
      if (error && error.kind === 'unauthorized') {
        store.clearToken();
        Object.assign(account, { loggedIn: false, username: '', balance: null, activeProxies: 0 });
        send('account', publicAccount());
      }
      return { ok: false, error: error.message || String(error), kind: error.kind };
    }
  });

  // ---------------------------------------------------------------- window and lifecycle
  function createWindow() {
    win = new BrowserWindow({
      width: 1100,
      height: 760,
      minWidth: 900,
      minHeight: 620,
      backgroundColor: '#0d0a07',
      title: 'SL_Proxy',
      icon: path.join(__dirname, 'assets', 'icon.png'),
      autoHideMenuBar: true,
      webPreferences: {
        preload: path.join(__dirname, 'preload.js'),
        contextIsolation: true,
        nodeIntegration: false,
        sandbox: true,
        spellcheck: false,
      },
    });
    win.removeMenu();
    win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
    win.webContents.setWindowOpenHandler(({ url }) => {
      if (url.startsWith('https://')) shell.openExternal(url);
      return { action: 'deny' };
    });
    win.webContents.on('will-navigate', (event) => event.preventDefault());
    win.on('closed', () => { win = null; });
  }

  app.on('second-instance', () => {
    if (!win) return;
    if (win.isMinimized()) win.restore();
    win.focus();
  });

  app.whenReady().then(async () => {
    const userData = app.getPath('userData');
    store = new Store(path.join(userData, 'data'), {
      available: () => safeStorage.isEncryptionAvailable(),
      encrypt: (text) => safeStorage.encryptString(text),
      decrypt: (buffer) => safeStorage.decryptString(buffer),
    });
    sysproxy = new SystemProxy(path.join(userData, 'data', 'sysproxy-backup.json'));
    const binaryPath = app.isPackaged
      ? path.join(process.resourcesPath, 'bin', 'sing-box.exe')
      : path.join(__dirname, 'bin', 'sing-box.exe');
    engine = new Engine({ binaryPath, workDir: path.join(userData, 'run') });
    api = createClient({ getToken: () => store.getToken() });
    account.loggedIn = Boolean(store.getToken());
    account.username = store.getUsername();

    engine.on('log', (line) => send('log', line));
    engine.on('traffic', (sample) => send('traffic', sample));
    engine.on('exit', ({ code, expected }) => {
      if (expected) return;
      sysproxy.disable().catch(() => {});
      setStatus({ phase: 'idle', error: `The engine stopped unexpectedly${code != null ? ` (exit code ${code})` : ''}. Open Logs for details.` });
    });

    // The app was killed while connected last time: give the user their normal proxy settings back.
    if (sysproxy.hasBackup) await sysproxy.disable();

    createWindow();
    if (account.loggedIn) handlers['account.refresh']().then(() => send('account', publicAccount())).catch(() => {});
  });

  app.on('before-quit', () => {
    if (quitting) return;
    quitting = true;
    engine?.killSync();
    sysproxy?.disableSync();
  });

  app.on('window-all-closed', () => app.quit());
}
