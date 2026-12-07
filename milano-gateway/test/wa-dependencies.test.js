'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { createRequire } = require('node:module');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { Client, LocalAuth } = require('whatsapp-web.js');
const { createClient } = require('../src/providers/wwebjs');

test('WhatsApp and the Gateway use the same Puppeteer and supported startup API', () => {
  const fromWhatsApp = createRequire(require.resolve('whatsapp-web.js'));
  assert.equal(fromWhatsApp.resolve('puppeteer'), require.resolve('puppeteer'));
  const puppeteer = fromWhatsApp('puppeteer');
  assert.equal(typeof puppeteer.launch, 'function');
  assert.equal(typeof puppeteer.connect, 'function');
});

test('reconnect closes the browser and reuses an existing LocalAuth profile', async (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'milano-auth-test-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const dataPath = path.join(root, 'wa-session');
  const session = path.join(dataPath, 'session-milano');
  fs.mkdirSync(session, { recursive: true });
  const state = path.join(session, 'profile-fixture');
  fs.writeFileSync(state, 'saved profile');

  const connect = async () => {
    const authStrategy = new LocalAuth({ dataPath, clientId: 'milano' });
    const client = createClient(Client, { authStrategy });
    await authStrategy.beforeBrowserInitialized();
    assert.equal(client.options.puppeteer.userDataDir, session);
    client.pupBrowser = {
      connected: true,
      async close() { this.connected = false; },
    };
    return client;
  };

  const first = await connect();
  await first.destroy();
  assert.equal(first.pupBrowser.connected, false);
  const reconnected = await connect();
  assert.equal(fs.readFileSync(state, 'utf8'), 'saved profile');

  // Explicit logout is distinct from stopping or reconnecting the browser.
  reconnected.pupPage = { async evaluate() {} };
  await reconnected.logout();
  assert.equal(reconnected.pupBrowser.connected, false);
  assert.equal(fs.existsSync(session), false);
});
