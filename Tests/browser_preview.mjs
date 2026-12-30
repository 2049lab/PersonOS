// Run only in a disposable Chromium / Chrome for Testing profile. No real host name or tabs.
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';
import {cp, mkdir, mkdtemp, readFile, rm, writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';

const {chromium} = createRequire(import.meta.url)(process.env.PLAYWRIGHT_CORE || 'playwright-core');
const contents = resolve(process.argv[2] || '.build/PersonOS.app/Contents');
const origin = 'chrome-extension://kcfaekcoilogeijnbcdoimegpgaapcip/';
const scratch = await mkdtemp(join(tmpdir(), 'personos-preview-'));
const profile = join(scratch, 'profile');
const extension = join(scratch, 'Browser');
const host = 'com.personos.test_' + process.pid;
const env = {...process.env, HOME: scratch, CFFIXED_USER_HOME: scratch, PERSONOS_HOME: join(scratch, 'data')};
delete env.PERSONOS_MEDIA;
let browser;
try {
  await cp(join(contents, 'Resources/Browser'), extension, {recursive: true});
  const native = join(extension, 'native.mjs');
  const source = await readFile(native, 'utf8');
  assert.ok(source.includes('com.personos.local'));
  await writeFile(native, source.replaceAll('com.personos.local', host));
  browser = await chromium.launchPersistentContext(profile, {
    executablePath: process.env.CHROME_TEST_BIN || chromium.executablePath(),
    env, headless: true, timeout: 30000,
    args: ['--disable-extensions-except=' + extension, '--load-extension=' + extension,
           '--disable-background-networking', '--disable-component-update', '--no-first-run',
           '--use-mock-keychain', '--password-store=basic']
  });
  browser.setDefaultTimeout(20000);
  await browser.route(/^https?:/, route => route.abort());
  const sw = browser.serviceWorkers()[0] || await browser.waitForEvent('serviceworker');
  assert.equal(sw.url(), origin + 'worker.js');
  const panel = await browser.newPage();
  await panel.goto(origin + 'panel.html');
  const request = message => panel.evaluate(data => chrome.runtime.sendMessage(data), message);
  assert.equal((await request({op: 'ping'})).ok, false);

  // Native messaging resolves the manifest for each short-lived helper. Reconnect without restarting.
  const wrapper = join(scratch, 'native-host');
  const quote = value => "'" + value.replaceAll("'", "'\\''") + "'";
  await writeFile(wrapper, [
    '#!/bin/sh', 'unset PERSONOS_MEDIA',
    'export HOME=' + quote(scratch) + ' CFFIXED_USER_HOME=' + quote(scratch),
    'export PERSONOS_HOME=' + quote(env.PERSONOS_HOME),
    'exec ' + quote(join(contents, 'Helpers/PersonOSBridge')) + ' "$@"', ''
  ].join('\n'), {mode: 0o700});
  for (const root of [profile, ...['Chromium', 'Google/Chrome for Testing'].map(
    name => join(scratch, 'Library/Application Support', name))]) {
    const folder = join(root, 'NativeMessagingHosts');
    await mkdir(folder, {recursive: true});
    await writeFile(join(folder, host + '.json'), JSON.stringify({
      name: host, description: 'PersonOS isolated test', type: 'stdio', allowed_origins: [origin],
      path: wrapper
    }));
  }
  const ping = await request({op: 'ping'});
  assert.ok(ping.ok && ping.value.enabled, JSON.stringify(ping));
  const fields = {kind: 'page', id: 'sample', title: 'Paper lanterns', text: 'Isolated preview',
                  url: 'https://example.invalid/page?token=discard'};
  const saved = await request({op: 'save', fields});
  assert.ok(saved.ok, JSON.stringify(saved));
  const read = await request({op: 'get', id: fields.id});
  assert.equal(read.value.item.text, fields.text);
  assert.equal(read.value.item.url, 'https://example.invalid/page');
  console.log('PASS  Public preview ID, missing host, re-registration, native ping and clip readback');
} finally {
  await browser?.close();
  await rm(scratch, {recursive: true, force: true, maxRetries: 3});
}
