import assert from 'node:assert/strict';
import test from 'node:test';

test('installation, browser startup and the extension panel report the loaded extension version', async () => {
  const calls = [];
  const listeners = {};
  const event = name => ({ addListener(fn) { listeners[name] = fn; } });
  const runtime = {
    id: 'fixture',
    getURL: path => 'chrome-extension://fixture/' + path,
    getManifest: () => ({ version: '7.8.9' }),
    onInstalled: event('install'), onStartup: event('startup'), onMessage: event('message'),
    sendNativeMessage(host, request, respond) {
      calls.push({ host, request });
      respond({ ok: true, version: '1', enabled: true });
    }
  };
  globalThis.chrome = {
    runtime, action: { onClicked: event('clicked') }, storage: { local: { get: async () => ({}) } }
  };
  try {
    await import('../worker.js');
    await listeners.install();
    await listeners.startup();
    const ping = (url, id = runtime.id) => new Promise(reply =>
      listeners.message({ op: 'ping', extensionVersion: 'spoof', browser: 'dia' }, { id, url }, reply));
    const panel = runtime.getURL('panel.html') + '?tab=5';
    assert.equal((await ping('https://example.test/')).ok, false);
    assert.equal((await ping(panel, 'other')).ok, false);
    assert.equal((await ping(panel)).ok, true);
    assert.equal(calls.length, 3);
    for (const call of calls) assert.deepEqual(call, {
      host: 'com.personos.local', request: { v: 1, action: 'ping', extensionVersion: '7.8.9' }
    });
  } finally {
    delete globalThis.chrome;
  }
});
