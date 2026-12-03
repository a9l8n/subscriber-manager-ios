'use strict';
const { contextBridge, ipcRenderer } = require('electron');

// الواجهة توصل بس لهاي الدوال؛ ما عندها Node ولا وصول للملفات.
contextBridge.exposeInMainWorld('gw', {
  call: (cmd, args) => ipcRenderer.invoke('gw:call', cmd, args),
  onChanged: (fn) => {
    const h = () => fn();
    ipcRenderer.on('gw:changed', h);
    return () => ipcRenderer.removeListener('gw:changed', h);
  },
});
