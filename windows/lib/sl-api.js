'use strict';
// SailorsLoot backend client. Same contract as the iOS/Mac app (SLAPIClient.swift): HTTPS only,
// Bearer token plus X-SL-Token (some hosts strip Authorization), JSON in and out. No API keys or
// secrets live in this app: it logs in with the user's own account and holds a revocable token.

const API_BASE = 'https://sailorsloot.xyz/wp-json/sl-proxy/v1/';
// Shown in the account's device list on the server.
const DEVICE_LABEL = 'SL_Proxy Windows';

class SLApiError extends Error {
  constructor(kind, message, status = 0) {
    super(message);
    this.name = 'SLApiError';
    this.kind = kind; // 'unauthorized' | 'server' | 'network' | 'decoding'
    this.status = status;
  }
}

const TEXT = {
  unauthorized: 'Please log in to your SailorsLoot account again.',
  network: 'Could not reach SailorsLoot. Check your connection and try again.',
  decoding: 'SailorsLoot sent a reply the app could not read.',
};

function buildUrl(path, query = {}) {
  const url = new URL(path, API_BASE);
  url.protocol = 'https:'; // never plain HTTP
  for (const [key, value] of Object.entries(query)) {
    if (value === undefined || value === null || value === '') continue;
    url.searchParams.set(key, String(value));
  }
  return url;
}

function createClient({ getToken, fetchImpl = globalThis.fetch } = {}) {
  async function send(path, { method = 'GET', query, body, authenticated = true, timeout = 20000 } = {}) {
    const url = buildUrl(path, query);
    const headers = { Accept: 'application/json' };
    if (authenticated) {
      const token = getToken();
      if (!token) throw new SLApiError('unauthorized', TEXT.unauthorized, 401);
      headers.Authorization = `Bearer ${token}`;
      headers['X-SL-Token'] = token;
    }
    let payload;
    if (body !== undefined) {
      headers['Content-Type'] = 'application/json';
      payload = JSON.stringify(body);
    }

    let response;
    let text;
    try {
      response = await fetchImpl(url, { method, headers, body: payload, signal: AbortSignal.timeout(timeout) });
      text = await response.text();
    } catch {
      throw new SLApiError('network', TEXT.network);
    }

    if (response.status === 401 && authenticated) throw new SLApiError('unauthorized', TEXT.unauthorized, 401);
    if (!response.ok) {
      let message;
      try { message = JSON.parse(text).message; } catch { /* not JSON */ }
      throw new SLApiError('server', message || `SailorsLoot answered with HTTP ${response.status}.`, response.status);
    }
    try {
      return text ? JSON.parse(text) : {};
    } catch {
      throw new SLApiError('decoding', TEXT.decoding);
    }
  }

  return {
    get: (path, query, options = {}) => send(path, { ...options, method: 'GET', query }),
    post: (path, body = {}, options = {}) => send(path, { ...options, method: 'POST', body }),
  };
}

module.exports = { API_BASE, DEVICE_LABEL, SLApiError, buildUrl, createClient };
