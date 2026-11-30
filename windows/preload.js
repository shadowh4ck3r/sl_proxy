'use strict';
const { contextBridge, ipcRenderer } = require('electron');

const EVENTS = new Set(['status', 'traffic', 'log', 'account']);

contextBridge.exposeInMainWorld('sl', {
  call: (name, args) => ipcRenderer.invoke('sl:call', name, args),
  on: (channel, callback) => {
    if (!EVENTS.has(channel)) return;
    ipcRenderer.on(channel, (_event, payload) => callback(payload));
  },
});
