'use strict';
// SL_Proxy for Windows: user interface. Plain DOM, no framework. All account / purchase / engine
// work happens in the main process; this file only draws and sends commands. Text is always set
// with textContent (never innerHTML), so server data cannot inject markup.

const $ = (selector, root = document) => root.querySelector(selector);

function h(tag, attrs = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (value === false || value === null || value === undefined) continue;
    if (key === 'class') el.className = value;
    else if (key.startsWith('on') && typeof value === 'function') el.addEventListener(key.slice(2), value);
    else if (key === 'value') el.value = value;
    else if (key === 'checked') el.checked = Boolean(value);
    else if (key === 'disabled') el.disabled = Boolean(value);
    else el.setAttribute(key, value === true ? '' : value);
  }
  for (const kid of kids.flat()) {
    if (kid === null || kid === undefined || kid === false) continue;
    el.append(kid instanceof Node ? kid : document.createTextNode(String(kid)));
  }
  return el;
}

function svg(tag, attrs = {}) {
  const el = document.createElementNS('http://www.w3.org/2000/svg', tag);
  for (const [key, value] of Object.entries(attrs)) el.setAttribute(key, value);
  return el;
}

async function call(name, args) {
  const reply = await window.sl.call(name, args);
  if (!reply.ok) {
    const error = new Error(reply.error);
    error.kind = reply.kind;
    throw error;
  }
  return reply.data;
}

// ------------------------------------------------------------------ state
const S = {
  page: 'home',
  status: { phase: 'idle', error: null, warning: null, proxy: '127.0.0.1:20080' },
  account: { loggedIn: false, username: '', balance: null },
  settings: {},
  nodes: [],
  selectedId: null,
  version: '',
  traffic: { up: 0, down: 0, history: [] },
  logs: [],
  market: {
    tab: 'list', items: [], page: 1, totalPages: 1, total: 0, query: '', country: '', countries: [],
    loading: false, error: '', buyingId: null, req: 0, history: [], historyLoading: false, historyError: '',
  },
  login: { busy: false, error: '' },
};

// ------------------------------------------------------------------ helpers
const rate = (n) => (n >= 1048576 ? `${(n / 1048576).toFixed(1)} MB/s` : n >= 1024 ? `${(n / 1024).toFixed(1)} KB/s` : `${n} B/s`);
const money = (value) => `₦${Number(value || 0).toLocaleString('en-NG', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
function timeLeft(iso) {
  const ms = new Date(iso).getTime() - Date.now();
  if (!Number.isFinite(ms)) return '';
  if (ms <= 0) return 'Expired';
  const hours = Math.floor(ms / 3600000);
  const minutes = Math.floor((ms % 3600000) / 60000);
  return hours > 0 ? `${hours}h ${minutes}m left` : `${minutes}m left`;
}
let toastTimer;
function toast(message) {
  const el = $('#toast');
  el.textContent = message;
  el.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove('show'), 3200);
}
const currentNode = () => S.nodes.find((n) => n.id === S.selectedId) || null;
const phaseText = () => ({ idle: 'Disconnected', starting: 'Connecting…', running: 'Connected', stopping: 'Disconnecting…' }[S.status.phase] || 'Disconnected');

function go(page) {
  S.page = page;
  renderSidebar();
  renderPage();
}

// ------------------------------------------------------------------ sidebar
const NAV = [['home', '⚡', 'Home'], ['proxies', '🌐', 'Proxies'], ['configs', '🗄', 'Configs'], ['settings', '⚙', 'Settings']];

function renderSidebar() {
  const side = $('#sidebar');
  side.replaceChildren(
    h('div', { class: 'brand' }, h('span', {}, 'SL>_')),
    ...NAV.map(([id, icon, label]) => h('button', { class: `nav-item${S.page === id ? ' active' : ''}`, onclick: () => go(id) },
      h('span', { class: 'ico' }, icon), label)),
    h('div', { class: 'spacer' }),
    h('div', { class: 'side-foot' },
      h('span', { class: 'pill' }, h('i', { class: `dot ${S.status.phase === 'running' ? 'ok' : S.status.phase === 'idle' ? '' : 'busy'}` }), phaseText()),
      h('span', {}, S.version ? `v${S.version}` : ''))
  );
}

// ------------------------------------------------------------------ home
async function toggleEngine() {
  try { await call('engine.toggle'); } catch (error) { toast(error.message); }
}

async function setSetting(patch) {
  try {
    S.settings = await call('settings.set', patch);
  } catch (error) {
    toast(error.message);
  }
  renderPage();
}

function renderHome() {
  const { phase, error, warning, proxy } = S.status;
  const node = currentNode();
  const running = phase === 'running';
  const busy = phase === 'starting' || phase === 'stopping';
  const modes = [['rule', 'Rule'], ['global', 'Global'], ['direct', 'Direct']];
  const modeHelp = {
    rule: 'Bypass your local network and the domains you list in Settings; proxy everything else.',
    global: 'Send all traffic through the selected server.',
    direct: 'Do not use the proxy.',
  }[S.settings.routingMode] || '';

  $('#content').replaceChildren(
    h('div', { class: 'hero' },
      h('button', { class: `power${running ? ' on' : ''}${busy ? ' busy' : ''}`, disabled: busy, title: running ? 'Disconnect' : 'Connect', onclick: toggleEngine }, '⏻'),
      h('div', { class: 'stat' }, phaseText()),
      error ? h('p', { class: 'err' }, error) : null,
      warning ? h('p', { class: 'warn' }, warning) : null
    ),
    h('div', { class: 'cols' },
      h('div', { class: 'card' },
        h('div', { class: 'muted small' }, 'Selected server'),
        node
          ? h('div', { class: 'row between' },
            h('div', { class: 'grow' }, h('div', { class: 'stat ellipsis' }, node.name),
              h('div', { class: 'muted small' }, `SOCKS5${node.expiresAt ? ` · ${timeLeft(node.expiresAt)}` : ''}`)),
            h('button', { class: 'btn small', onclick: () => go('configs') }, 'Change'))
          : h('div', { class: 'row between' }, h('span', { class: 'muted' }, 'None yet'),
            h('button', { class: 'btn small primary', onclick: () => go('proxies') }, 'Get a proxy'))
      ),
      h('div', { class: 'card' },
        h('div', { class: 'muted small' }, 'Local proxy (HTTP + SOCKS5)'),
        h('div', { class: 'row between' },
          h('div', { class: 'stat mono' }, proxy),
          h('button', { class: 'btn small', onclick: async () => { await call('util.copy', { text: proxy }); toast('Address copied'); } }, 'Copy')),
        h('div', { class: 'muted small' }, S.settings.setSystemProxy ? 'Windows is pointed at it automatically while connected.' : 'Windows system proxy is off: set this address in your apps.')
      )
    ),
    h('div', { class: 'card' },
      h('div', { class: 'seg' }, modes.map(([id, label]) => h('button', {
        class: S.settings.routingMode === id ? 'on' : '', onclick: () => setSetting({ routingMode: id }),
      }, label))),
      h('div', { class: 'muted small' }, modeHelp)
    ),
    h('div', { class: 'card' },
      h('div', { class: 'row between' },
        h('div', {}, h('div', { class: 'muted small' }, 'Download'), h('div', { class: 'stat', id: 't-down' }, rate(S.traffic.down))),
        h('div', {}, h('div', { class: 'muted small' }, 'Upload'), h('div', { class: 'stat', id: 't-up' }, rate(S.traffic.up)))),
      (() => { const el = svg('svg', { class: 'spark', viewBox: '0 0 300 60', preserveAspectRatio: 'none', id: 'spark' }); el.append(svg('polyline', { points: '' })); return el; })()
    )
  );
  drawSpark();
}

function drawSpark() {
  const line = $('#spark polyline');
  if (!line) return;
  const data = S.traffic.history;
  const max = Math.max(1024, ...data);
  line.setAttribute('points', data.map((value, i) => `${(i * 300) / 59},${58 - (value / max) * 54}`).join(' '));
}

// ------------------------------------------------------------------ proxies
async function doLogin() {
  const identifier = $('#login-id').value;
  const password = $('#login-pw').value;
  if (!identifier.trim() || !password) { S.login.error = 'Enter your username and password.'; renderPage(); return; }
  S.login = { busy: true, error: '' };
  renderPage();
  try {
    S.account = await call('account.login', { identifier, password });
    S.login = { busy: false, error: '' };
    renderPage();
    loadCountries();
    loadMarket(true);
  } catch (error) {
    S.login = { busy: false, error: error.message };
    renderPage();
  }
}

function renderLogin() {
  const onEnter = (event) => { if (event.key === 'Enter') doLogin(); };
  $('#content').replaceChildren(h('div', { class: 'login' },
    h('h1', {}, 'Sign in to SailorsLoot'),
    h('p', { class: 'muted' }, 'Live SOCKS5 proxies with real-time monitoring. Buy one and it connects in seconds.'),
    h('div', { class: 'card' },
      h('label', { class: 'field' }, h('span', {}, 'Username or email'), h('input', { type: 'text', id: 'login-id', autocomplete: 'username', onkeydown: onEnter })),
      h('label', { class: 'field' }, h('span', {}, 'Password'), h('input', { type: 'password', id: 'login-pw', autocomplete: 'current-password', onkeydown: onEnter })),
      S.login.error ? h('p', { class: 'err' }, S.login.error) : null,
      h('button', { class: 'btn primary', disabled: S.login.busy, onclick: doLogin }, S.login.busy ? 'Signing in…' : 'Log in'),
      h('p', { class: 'muted small' }, 'Your password is sent only to sailorsloot.xyz over HTTPS and is never stored. The app keeps a revocable login token, encrypted by Windows.')
    ),
    h('p', { class: 'muted' }, 'No account? ', h('a', { href: '#', onclick: (e) => { e.preventDefault(); call('util.open', { url: 'https://sailorsloot.xyz/register/' }); } }, 'Sign up'))
  ));
}

async function loadCountries() {
  try { S.market.countries = (await call('market.filters', {})).countries || []; renderPage(); } catch { /* filter is optional */ }
}

async function loadMarket(reset) {
  const m = S.market;
  if (reset) { m.page = 1; m.items = []; }
  m.req += 1;
  const mine = m.req;
  m.loading = true;
  m.error = '';
  renderMarketBody();
  try {
    const reply = await call('market.list', { page: m.page, q: m.query, country: m.country });
    if (mine !== m.req) return;
    m.items = reset ? reply.items : m.items.concat(reply.items);
    m.total = reply.total;
    m.page = reply.page;
    m.totalPages = reply.total_pages;
  } catch (error) {
    if (mine !== m.req) return;
    m.error = error.message;
    if (!reset) m.page = Math.max(1, m.page - 1);
  }
  m.loading = false;
  renderMarketBody();
}

async function loadHistory() {
  const m = S.market;
  m.historyLoading = true;
  m.historyError = '';
  renderMarketBody();
  try { m.history = await call('market.history'); } catch (error) { m.historyError = error.message; }
  m.historyLoading = false;
  renderMarketBody();
}

async function buy(item) {
  const place = item.city || item.country_code;
  if (!window.confirm(`Buy this ${place} proxy for ${money(item.price)}?\n\nThe server checks that it is live first; this can take up to a minute.`)) return;
  const m = S.market;
  m.buyingId = item.id;
  renderMarketBody();
  try {
    const reply = await call('market.buy', { id: item.id, label: place });
    S.account = reply.account;
    S.nodes = reply.nodes;
    S.selectedId = reply.selectedId;
    toast(`Connecting to ${place}`);
    m.buyingId = null;
    go('home');
  } catch (error) {
    m.buyingId = null;
    m.error = error.message;
    toast(error.message);
    renderPage();
  }
}

async function connectHistory(item) {
  try {
    const reply = await call('market.connect', { username: item.username });
    S.nodes = reply.nodes;
    S.selectedId = reply.selectedId;
    go('home');
  } catch (error) { toast(error.message); }
}

function msChip(ms) {
  if (ms === null || ms === undefined) return null;
  return h('span', { class: `chip-ms ${ms <= 150 ? 'good' : ms <= 400 ? 'mid' : 'slow'}` }, `${ms}ms`);
}

function listingCard(item) {
  const buying = S.market.buyingId === item.id;
  return h('div', { class: 'card proxy' },
    h('div', { class: 'row' },
      h('div', { class: 'flag' }, item.country_code),
      h('div', { class: 'grow' },
        h('div', {}, h('b', {}, item.city || item.country_code), ' ', h('span', { class: 'muted' }, item.state || '')),
        h('div', { class: 'small muted mono' }, msChip(item.ping_ms), item.ping_ms != null ? ' · ' : '', item.ip_masked)),
      h('button', { class: 'btn primary', disabled: S.market.buyingId !== null, onclick: () => buy(item) }, buying ? 'Buying…' : `Buy ${money(item.price)}`)),
    h('div', { class: 'meta' },
      h('div', {}, h('span', { class: 'muted small' }, 'State'), h('b', {}, item.state || '–')),
      h('div', {}, h('span', { class: 'muted small' }, 'City'), h('b', {}, item.city || '–')),
      h('div', {}, h('span', { class: 'muted small' }, 'ZIP'), h('b', {}, item.zip || '–')),
      h('div', {}, h('span', { class: 'muted small' }, 'ISP'), h('b', {}, item.isp || '–'))));
}

function historyCard(item) {
  const left = timeLeft(item.expires_at);
  return h('div', { class: 'card proxy' },
    h('div', { class: 'row' },
      h('div', { class: 'flag' }, (item.country || '??').slice(0, 2).toUpperCase()),
      h('div', { class: 'grow' },
        h('div', {}, h('b', {}, item.city || item.country), ' ', h('span', { class: 'muted' }, item.isp || '')),
        h('div', { class: 'small muted mono' }, item.ip_masked, ' · ', left)),
      h('button', { class: 'btn primary', disabled: left === 'Expired', onclick: () => connectHistory(item) }, 'Connect')));
}

function renderMarketBody() {
  const body = $('#market-body');
  if (!body) return;
  const m = S.market;
  if (m.tab === 'list') {
    body.replaceChildren(
      m.error ? h('p', { class: 'err' }, m.error) : null,
      !m.loading && !m.error && m.items.length === 0 ? h('p', { class: 'muted' }, 'No proxies match your search.') : null,
      h('div', { class: 'grid' }, m.items.map(listingCard)),
      m.loading ? h('p', { class: 'muted' }, 'Loading…') : null,
      !m.loading && m.page < m.totalPages ? h('p', {}, h('button', { class: 'btn', onclick: () => { m.page += 1; loadMarket(false); } }, 'Load more')) : null
    );
  } else {
    body.replaceChildren(
      m.historyError ? h('p', { class: 'err' }, m.historyError) : null,
      m.historyLoading ? h('p', { class: 'muted' }, 'Loading…') : null,
      !m.historyLoading && !m.historyError && m.history.length === 0 ? h('p', { class: 'muted' }, 'You have no active proxies from the last 24 hours.') : null,
      h('div', { class: 'grid' }, m.history.map(historyCard))
    );
  }
}

let searchTimer;
function renderProxies() {
  if (!S.account.loggedIn) { renderLogin(); return; }
  const m = S.market;
  $('#content').replaceChildren(
    h('div', { class: 'page-head' },
      h('div', {}, h('h1', {}, 'Proxies'), h('p', { class: 'sub' }, `@${S.account.username}`)),
      h('div', { class: 'row' },
        h('span', { class: 'pill' }, S.account.balance === null ? '₦ --' : money(S.account.balance)),
        h('button', { class: 'btn small', title: 'Refresh', onclick: async () => { try { S.account = await call('account.refresh'); } catch (e) { toast(e.message); } m.tab === 'list' ? loadMarket(true) : loadHistory(); renderPage(); } }, '⟳'))),
    h('div', { class: 'tabs' },
      h('button', { class: m.tab === 'list' ? 'on' : '', onclick: () => { m.tab = 'list'; renderPage(); } }, 'Proxy List'),
      h('button', { class: m.tab === 'history' ? 'on' : '', onclick: () => { m.tab = 'history'; renderPage(); loadHistory(); } }, '24H List')),
    m.tab === 'list'
      ? h('div', { class: 'toolbar' },
        h('input', { type: 'text', placeholder: 'Search IP / City / ZIP / ISP', value: m.query, oninput: (e) => { m.query = e.target.value; clearTimeout(searchTimer); searchTimer = setTimeout(() => loadMarket(true), 450); } }),
        h('select', { onchange: (e) => { m.country = e.target.value; loadMarket(true); } },
          h('option', { value: '' }, 'All countries'),
          m.countries.map((c) => h('option', { value: c, selected: c === m.country }, c))))
      : null,
    h('div', { id: 'market-body' })
  );
  renderMarketBody();
}

// ------------------------------------------------------------------ configs
function renderConfigs() {
  const f = { name: '', host: '', port: '', username: '', password: '' };
  const field = (label, key, type = 'text') => h('label', { class: 'field' }, h('span', {}, label),
    h('input', { type, oninput: (e) => { f[key] = e.target.value; }, autocomplete: 'off' }));
  const add = async () => {
    try {
      const reply = await call('nodes.addManual', f);
      S.nodes = reply.nodes;
      S.selectedId = reply.selectedId;
      toast('Server added');
      renderPage();
    } catch (error) { toast(error.message); }
  };
  $('#content').replaceChildren(
    h('div', { class: 'page-head' }, h('div', {}, h('h1', {}, 'Configs'), h('p', { class: 'sub' }, 'Servers the app can connect through.'))),
    S.nodes.length === 0 ? h('p', { class: 'muted' }, 'No servers yet. Buy one in Proxies, or add a SOCKS5 server below.') : null,
    S.nodes.map((node) => h('div', { class: 'card' },
      h('div', { class: 'row' },
        h('div', { class: 'grow' },
          h('div', { class: 'row' }, h('b', {}, node.name), h('span', { class: 'badge' }, node.source === 'sailorsloot' ? 'SailorsLoot' : 'Manual')),
          h('div', { class: 'small muted mono ellipsis' }, `${node.host}:${node.port}`, node.expiresAt ? ` · ${timeLeft(node.expiresAt)}` : '')),
        node.id === S.selectedId
          ? h('span', { class: 'badge' }, 'Selected')
          : h('button', { class: 'btn small', onclick: async () => { try { const r = await call('nodes.select', { id: node.id }); S.nodes = r.nodes; S.selectedId = r.selectedId; renderPage(); } catch (e) { toast(e.message); } } }, 'Use'),
        h('button', { class: 'btn small danger', onclick: async () => { if (!window.confirm(`Delete “${node.name}”?`)) return; try { const r = await call('nodes.remove', { id: node.id }); S.nodes = r.nodes; S.selectedId = r.selectedId; renderPage(); } catch (e) { toast(e.message); } } }, 'Delete')))),
    h('h2', {}, 'Add a SOCKS5 server'),
    h('div', { class: 'card' },
      field('Name (optional)', 'name'), field('Server address', 'host'), field('Port', 'port', 'number'),
      field('Username (optional)', 'username'), field('Password (optional)', 'password', 'password'),
      h('button', { class: 'btn primary', onclick: add }, 'Add server'))
  );
}

// ------------------------------------------------------------------ settings
function toggleRow(label, help, key) {
  return h('div', { class: 'card' }, h('div', { class: 'row between' },
    h('div', { class: 'grow' }, h('div', {}, label), h('div', { class: 'muted small' }, help)),
    h('label', { class: 'switch' }, h('input', { type: 'checkbox', checked: S.settings[key], onchange: (e) => setSetting({ [key]: e.target.checked }) }), h('i'))));
}

async function loadLogs() {
  try { S.logs = await call('util.logs'); } catch { /* none */ }
  const box = $('#log-box');
  if (box) { box.textContent = S.logs.join('\n'); box.scrollTop = box.scrollHeight; }
}

function renderSettings() {
  const draft = { port: S.settings.port, remoteDNS: S.settings.remoteDNS, localDNS: S.settings.localDNS, directDomains: (S.settings.directDomains || []).join('\n') };
  const saveField = (patch, okText) => async () => { try { S.settings = await call('settings.set', patch()); toast(okText); renderPage(); } catch (e) { toast(e.message); } };
  $('#content').replaceChildren(
    h('div', { class: 'page-head' }, h('div', {}, h('h1', {}, 'Settings'))),
    h('h2', {}, 'Account'),
    h('div', { class: 'card' }, S.account.loggedIn
      ? h('div', { class: 'row between' }, h('div', {}, h('div', {}, `@${S.account.username}`), h('div', { class: 'muted small' }, S.account.balance === null ? '' : `Balance ${money(S.account.balance)}`)),
        h('button', { class: 'btn', onclick: async () => { S.account = await call('account.logout'); S.market.items = []; S.market.history = []; toast('Logged out'); renderPage(); } }, 'Log out'))
      : h('div', { class: 'row between' }, h('span', { class: 'muted' }, 'Not signed in'), h('button', { class: 'btn primary', onclick: () => go('proxies') }, 'Sign in'))),
    h('h2', {}, 'Connection'),
    toggleRow('Set Windows system proxy', 'Points Edge, Chrome and most apps at SL_Proxy while connected. Restored on disconnect.', 'setSystemProxy'),
    toggleRow('Bypass local network', 'Keep 192.168.x.x, 10.x.x.x and similar addresses direct.', 'bypassLAN'),
    toggleRow('Sniff domains', 'Reads the site name from encrypted connections so routing rules and DNS see it.', 'sniffing'),
    h('div', { class: 'card' },
      h('label', { class: 'field' }, h('span', {}, 'Local proxy port (1024–65535)'), h('input', { type: 'number', value: draft.port, oninput: (e) => { draft.port = e.target.value; } })),
      h('button', { class: 'btn', onclick: saveField(() => ({ port: draft.port }), 'Port saved') }, 'Save port')),
    h('h2', {}, 'DNS'),
    h('div', { class: 'card' },
      h('label', { class: 'field' }, h('span', {}, 'Remote DNS (answers for proxied sites)'), h('input', { type: 'text', value: draft.remoteDNS, oninput: (e) => { draft.remoteDNS = e.target.value; } })),
      h('label', { class: 'field' }, h('span', {}, 'Local DNS (direct traffic; "local" = Windows resolver)'), h('input', { type: 'text', value: draft.localDNS, oninput: (e) => { draft.localDNS = e.target.value; } })),
      h('button', { class: 'btn', onclick: saveField(() => ({ remoteDNS: draft.remoteDNS, localDNS: draft.localDNS }), 'DNS saved') }, 'Save DNS')),
    h('h2', {}, 'Always direct (Rule mode)'),
    h('div', { class: 'card' },
      h('label', { class: 'field' }, h('span', {}, 'One domain per line, e.g. mybank.com'), h('textarea', { oninput: (e) => { draft.directDomains = e.target.value; } }, draft.directDomains)),
      h('button', { class: 'btn', onclick: saveField(() => ({ directDomains: draft.directDomains }), 'Saved') }, 'Save list')),
    h('h2', {}, 'Logs'),
    h('div', { class: 'card' }, h('details', { ontoggle: (e) => { if (e.target.open) loadLogs(); } },
      h('summary', {}, 'Engine log'),
      h('pre', { class: 'logs', id: 'log-box' }),
      h('p', {}, h('button', { class: 'btn small', onclick: async () => { await call('util.copy', { text: S.logs.join('\n') }); toast('Logs copied'); } }, 'Copy logs'))))
  );
}

// ------------------------------------------------------------------ routing of pages
function renderPage() {
  if (S.page === 'home') renderHome();
  else if (S.page === 'proxies') renderProxies();
  else if (S.page === 'configs') renderConfigs();
  else renderSettings();
}

// ------------------------------------------------------------------ boot
window.sl.on('status', (status) => {
  S.status = status;
  renderSidebar();
  if (S.page === 'home') renderHome();
});
window.sl.on('traffic', ({ up, down }) => {
  S.traffic.up = up;
  S.traffic.down = down;
  S.traffic.history.push(down);
  if (S.traffic.history.length > 60) S.traffic.history.shift();
  const downEl = $('#t-down');
  if (downEl) { downEl.textContent = rate(down); $('#t-up').textContent = rate(up); drawSpark(); }
});
window.sl.on('log', (line) => {
  S.logs.push(line);
  if (S.logs.length > 300) S.logs.shift();
  const box = $('#log-box');
  if (box) { box.textContent += `${box.textContent ? '\n' : ''}${line}`; box.scrollTop = box.scrollHeight; }
});
window.sl.on('account', (account) => {
  S.account = account;
  if (S.page === 'proxies') renderPage();
});

(async function boot() {
  const state = await call('app.state');
  Object.assign(S, { account: state.account, status: state.status, settings: state.settings, nodes: state.nodes, selectedId: state.selectedId, version: state.version });
  renderSidebar();
  renderPage();
  if (S.account.loggedIn) { loadCountries(); loadMarket(true); }
  setInterval(() => { if (S.page === 'home' && S.status.phase === 'running') renderHome(); }, 30000); // refresh "time left"
})();
