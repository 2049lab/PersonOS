// Isolated tests. No system profile, live web page, installed host, account or UI automation.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { cp, mkdtemp, mkdir, readFile, writeFile, rm, symlink } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { tmpdir } from 'node:os';

const { chromium } = createRequire(import.meta.url)(process.env.PLAYWRIGHT_CORE || 'playwright-core');
const src = fileURLToPath(new URL('../', import.meta.url));
const scratch = await mkdtemp(join(tmpdir(), 'personos-extension-'));
const extension = join(scratch, 'extension');
const profile = join(scratch, 'profile');
const store = join(scratch, 'storage');
const id = 'fmiijgjgdlcnhfclofbhpmamhhjegbdn';
const origin = 'chrome-extension://' + id + '/';
const bridge = process.env.PERSONOS_TEST_BRIDGE;
const shellQuote = value => "'" + value.replaceAll("'", "'\\''") + "'";
let browser;

try {
  await cp(src, extension, { recursive: true });
  // Use a unique host name in the test copy so it cannot call an installed connector.
  const host = 'com.personos.test_' + process.pid;
  const file = join(extension, 'native.mjs');
  if (bridge) {
    await writeFile(file, (await readFile(file, 'utf8')).replace('com.personos.local', host));
    // The helper needs its installed Python runtime, never the user's data.
    const runtime = 'Library/Application Support/PersonOS/Runtime';
    await mkdir(join(scratch, 'Library/Application Support/PersonOS'), { recursive: true });
    await symlink(join(process.env.HOME, runtime), join(scratch, runtime));
    const run = join(scratch, 'run-host');
    await writeFile(run, [
      '#!/bin/sh',
      'unset PERSONOS_MEDIA',
      'export PERSONOS_HOME=' + shellQuote(store),
      'exec ' + shellQuote(resolve(bridge)) + ' "$@"', ''
    ].join('\n'), { mode: 0o700 });
    const locations = [profile, ...['Chromium', 'Google/Chrome', 'Google/Chrome for Testing']
      .map(name => join(scratch, 'Library/Application Support', name))];
    for (const location of locations) {
      const dir = join(location, 'NativeMessagingHosts');
      await mkdir(dir, { recursive: true });
      await writeFile(join(dir, host + '.json'), JSON.stringify({
        name: host, description: 'PersonOS isolated test', path: run, type: 'stdio', allowed_origins: [origin]
      }));
    }
  } else {
    await writeFile(file, await readFile(join(src, 'tests/mock-host.mjs')));
  }
  await writeFile(join(extension, 'tests/blank.html'), '<!doctype html><title>Connector smoke</title>');
  // Only this throwaway fixture copy has access to synthetic web pages without
  // clicking the toolbar. The shipping manifest has no persistent host grants.
  const mf = join(extension, 'manifest.json');
  const manifest = JSON.parse(await readFile(mf, 'utf8'));
  assert.equal(manifest.host_permissions, undefined);
  manifest.host_permissions = ['<all_urls>'];
  manifest.permissions.push('bookmarks');
  manifest.optional_permissions = [];
  await writeFile(mf, JSON.stringify(manifest));
  const env = { ...process.env, HOME: scratch, CFFIXED_USER_HOME: scratch, PERSONOS_HOME: store };
  delete env.PERSONOS_MEDIA;
  const launch = () => chromium.launchPersistentContext(profile, {
    executablePath: process.env.CHROME_TEST_BIN || chromium.executablePath(),
    headless: true, env, viewport: { width: 380, height: 790 },
    args: ['--disable-extensions-except=' + extension, '--load-extension=' + extension,
           '--disable-background-networking', '--disable-component-update', '--no-first-run']
  });
  browser = await launch();
  browser.setDefaultTimeout(7500);
  await browser.route(/^https?:/, route => route.abort());
  const sw = browser.serviceWorkers()[0] || await browser.waitForEvent('serviceworker');
  assert.equal(sw.url(), origin + 'worker.js');
  const api = await browser.newPage();
  await api.goto(origin + 'tests/blank.html');
  const ping = await api.evaluate(async () => {
    const { sendLocal } = await import('../native.mjs');
    return sendLocal({ action: 'ping' });
  });
  assert.equal(ping.ok, true);
  if (bridge) {
    const denied = await api.evaluate(async () => {
      const { sendLocal } = await import('../native.mjs');
      const request = { action: 'saveDialogue', id: 'excluded', kind: 'conversation',
        title: 'test', source: 'ChatGPT', url: 'https://chatgpt.com/c/test' };
      const errors = [];
      for (const turn of [{role:'user', text:'API_KEY=example-fixture'}, {role:'tool', text:'hidden'}]) {
        try { await sendLocal({...request,turns:[turn]}); } catch (error) { errors.push(error.message); }
      }
      return errors;
    });
    assert.equal(denied.length, 2);
    assert.match(denied[0], /疑似凭据/);
  }
  console.log('PASS', bridge ? 'real isolated native bridge' : 'mock native bridge', id);
  let sample = browser.pages()[0];
  const openFixture = async (url, html) => {
    await sample.route(url, route => route.fulfill({
      status: 200, contentType: 'text/html;charset=UTF-8',
      body: '<!doctype html><title>Paper Lanterns</title>' + html
    }));
    await sample.goto(url);
  };
  await openFixture('https://fixture.invalid/story?id=12&token=fake', [
    '<nav>NO NAV</nav><main><h1>Paper Lanterns</h1>',
    '<p id="selected">海边的风吹动了纸灯笼。</p>',
    '<textarea>NO FORM</textarea><p hidden>NO HIDDEN</p>',
    '<div contenteditable="true">NO DRAFT</div></main>'
  ].join(''));
  await sample.bringToFront();
  const target = await sw.evaluate(async () => {
    const [tab] = await chrome.tabs.query({active: true, lastFocusedWindow: true});
    return { tab: tab.id, window: tab.windowId };
  });
  const url = origin + 'panel.html?' + new URLSearchParams(target);
  const [panel] = await Promise.all([
    browser.waitForEvent('page'),
    sw.evaluate(url => chrome.windows.create({url, type:'popup', width:380, height:790}), url)
  ]);
  const errors = [];
  await panel.waitForURL(url);
  await panel.waitForLoadState();
  panel.on('pageerror', e => errors.push(e.message));
  const text = key => panel.locator('#' + key).innerText();
  const click = key => panel.locator('#' + key).click();
  const refresh = async () => { await click('more'); await click('refresh'); };
  async function wait(predicate) {
    try { await panel.waitForFunction(predicate); }
    catch (e) {
      console.error(await panel.locator('body').innerText(), errors);
      throw e;
    }
  }
  await wait(() => document.querySelector('#status')?.textContent === '本机已连接' && !document.querySelector('#compose').hidden);
  assert.match(await text('preview'), /纸灯笼/);
  assert.doesNotMatch(await text('preview'), /NO /);
  assert.equal(await panel.evaluate(() => document.body.scrollWidth > innerWidth), false);
  if (process.env.PANEL_TEST_SCREEN) await panel.screenshot({path: process.env.PANEL_TEST_SCREEN});
  assert.equal(await panel.locator('#note').isVisible(), false);
  assert.equal(await panel.locator('#tags').isVisible(), false);
  await click('annotate');
  await panel.fill('#note', '这是一条批注');
  await panel.keyboard.press('Escape');
  assert.equal(await panel.locator('#note').isVisible(), false);
  await click('tag');
  await panel.fill('#tags', '设计, 设计 阅读');
  const save = async () => {
    await click('save');
    await wait(() => document.querySelector('#save').classList.contains('done'));
  };
  await save();
  await click('history');
  await panel.locator('#items .row').first().click();
  await wait(() => !document.querySelector('#detail').hidden);
  assert.equal(await text('detail-note'), '这是一条批注');
  assert.equal(await text('detail-tags'), '#设计  #阅读'.replace('  ', ' '));
  await click('back');
  await click('back');
  await sample.evaluate(() => {
    const r = document.createRange();
    r.selectNodeContents(document.querySelector('#selected'));
    getSelection().removeAllRanges();
    getSelection().addRange(r);
  });
  await refresh();
  await wait(() => !document.querySelector('#selection').hidden);
  assert.equal(await panel.locator('#quote').isChecked(), false);
  await click('quote');
  assert.equal(await text('preview'), '海边的风吹动了纸灯笼。');
  await save();
  assert.equal(await sample.evaluate(() => CSS.highlights.has('personos-quote')), true);
  await click('more');
  await click('screen');
  await wait(() => document.querySelector('#screen-preview').naturalWidth > 0);
  await save();
  await click('history');
  await panel.fill('#query', '纸灯笼');
  await wait(() => document.querySelectorAll('#items .row').length === 2);
  await click('back');
  await click('more');
  await click('settings');
  assert.equal(await panel.locator('#providers input').count(), 3);
  assert.equal(await panel.locator('#preferences .option input:checked').count(), 0);
  if (process.env.PERSONOS_GUIDE_DIR) await panel.screenshot({path: join(process.env.PERSONOS_GUIDE_DIR, 'browser-settings.png')});
  await click('back');
  for (const [source, route, user, bot] of [
    ['ChatGPT', 'https://chatgpt.com/c/test123', 'div data-message-author-role="user"', 'div data-message-author-role="assistant"'],
    ['Claude', 'https://claude.ai/chat/test123', 'div data-testid="user-message"', 'div class="font-claude-response"'],
    ['Gemini', 'https://gemini.google.com/app/test123', 'user-query', 'model-response']
  ]) {
    await openFixture(route, '<main><' + user + '>提问</' + user.split(' ')[0] + '><' +
      bot + '>回答</' + bot.split(' ')[0] + '></main>');
    await refresh();
    await panel.waitForFunction(source => document.querySelector('#site').textContent === source, source);
    await wait(() => document.querySelector('#count').textContent === '2 条消息');
    assert.match(await text('preview'), /提问/);
    assert.match(await text('preview'), /回答/);
    if (source === 'ChatGPT' && process.env.PERSONOS_GUIDE_DIR)
      await panel.screenshot({path: join(process.env.PERSONOS_GUIDE_DIR, 'browser-dialogue.png')});
    await save();
  }
  await click('history');
  await panel.fill('#query', '');
  await wait(() => document.querySelectorAll('#items .row').length === 6);
  await panel.selectOption('#filter', 'Claude');
  assert.equal(await panel.locator('#items .row').count(), 1);
  await click('more');
  await click('log');
  await wait(() => document.querySelectorAll('#logs .record').length === 6);
  assert.equal(errors.length, 0, errors.join('\n'));
  assert.equal((await text('logs')).includes('Paper Lanterns'), false);
  console.log('PASS page + selection + note/tags + screenshot + 3 conversation types + get/list/search/log');
  // The fixture-only host grant above stands in for the native permission sheet.
  const configure = (site, enabled) => panel.evaluate(({site,enabled}) =>
    chrome.runtime.sendMessage({op:'configure', site, enabled}), {site,enabled});
  const setGemini = await configure('Gemini',true);
  assert.equal(setGemini.ok, true, setGemini.error);
  await sample.reload();
  await sample.bringToFront();
  await wait(() => document.querySelectorAll('#logs .record').length === 7);
  const list = () => panel.evaluate(async () => (await chrome.runtime.sendMessage({op:'list'})).value.items);
  const thread = async () => (await list()).find(item => item.id.startsWith('thread-'));
  const stable = await thread();
  await sample.evaluate(() => {
    const question = document.createElement('user-query');
    question.textContent = '第二问';
    document.querySelector('main').append(question);
  });
  await sample.waitForTimeout(2850);
  assert.equal((await thread()).text, stable.text, 'unanswered questions must not replace a complete turn');
  await sample.evaluate(() => {
    const response = document.createElement('model-response');
    response.setAttribute('aria-busy', 'true');
    response.textContent = '第二条回答';
    document.querySelector('main').append(response);
  });
  await sample.waitForTimeout(2850);
  assert.equal((await thread()).text, stable.text, 'a pause while the model generates is not completion');
  await sample.evaluate(() => document.querySelector('model-response[aria-busy]').removeAttribute('aria-busy'));
  await wait(() => document.querySelectorAll('#logs .record').length === 8);
  const saved = await list();
  const auto = saved.filter(item => item.id.startsWith('thread-'));
  assert.equal(auto.length,1);
  assert.match(auto[0].text,/第二条回答/);
  assert.equal(saved.filter(item => item.url.includes('token=')).length,0);
  const off = await configure('Gemini',false);
  assert.equal(off.ok, true, off.error);
  await sample.evaluate(() => { document.querySelector('model-response').textContent = '关闭后的新内容'; });
  await sample.waitForTimeout(2800); // Longer than the watcher debounce interval.
  assert.doesNotMatch((await list()).find(item => item.id === auto[0].id).text,/关闭后的新内容/);
  console.log('PASS explicit sync, same-thread update, stop on opt-out');
  const book = await configure('bookmarks',true);
  assert.equal(book.ok,true,book.error);
  await sw.evaluate(() => chrome.bookmarks.create({
    title:'Fixture bookmark',url:'https://bookmark.invalid/post?id=42&token=fake'
  }));
  await wait(() => document.querySelectorAll('#logs .record').length === 9);
  const bookmark = (await list()).find(item => item.kind === 'bookmark');
  assert.equal(bookmark.url,'https://bookmark.invalid/post?id=42');
  assert.equal(bookmark.text,'Fixture bookmark');
  await configure('bookmarks',false);
  console.log('PASS bookmark metadata when enabled');
  await click('back');
  const beforeVideo = (await list()).length;
  assert.equal(await panel.locator('#video,.switch').count(), 0);
  assert.equal((await list()).length, beforeVideo);
  // Three synthetic 16 × 16 black frames, encoded locally as WebM. No live web requests.
  const clip = 'GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwH/////////EU2bdKtNu4tTq4QVSalmU6yBoU27i1OrhBZUrmtTrIG7TbuMU6uEElTDZ1OsggEI7AEAAAAAAABoAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVSalmlSrXsYMPQkBNgIRMYXZmV0GETGF2ZhZUrmvIrgEAAAAAAAA/14EBc8WIAAAAAAAAAAGcgQAitZyDdW5kiIEAhoVWX1ZQOIOBASPjg4Q7msoA4JCwgRC6gRCagQJVsIRVuYEBElTDZ6xzc6ljwItjxYgAAAAAAAAAAWfImEWjh0VOQ09ERVJEh4tMYXZjIGxpYnZweB9DtnXC54EAo6OBAACAEAIAnQEqEAAQAABHCIWFiJmEiAICAAwNYAD+/6tQgKOYgQPoALEBAAUQrAAYADA/9AwAAAD+9rkAH0O2dZ7nggfQo5iBAAAAsQEABRCsABgAMD/0DAAAAP72uQA=';
  const videoPage = 'https://www.youtube.com/watch?v=abcDE12xy_Z';
  await openFixture(videoPage + '&token=private',
    '<main>Video description<video id="movie" width="320" height="180" src="data:video/webm;base64,' +
    clip + '"></video></main>');
  await sample.waitForFunction(() => document.querySelector('video').readyState >= 2);
  await refresh();
  await wait(() => document.querySelector('#site').title.includes('youtube.com'));
  await click('annotate');
  await panel.fill('#note', '镜头顺序');
  await click('tag');
  await panel.fill('#tags', '电影 电影 设计');
  assert.equal(await panel.locator('#moment').isVisible(),false);
  await sample.evaluate(() => {
    const video = document.querySelector('video');
    const shown = video.addTextTrack('captions');
    shown.mode = 'showing';
    shown.addCue(new VTTCue(0, 0.6, 'INACTIVE'));
    shown.addCue(new VTTCue(0.7, 1.8, '<b>不同时刻</b>的光'));
    const hidden = video.addTextTrack('subtitles');
    hidden.mode = 'hidden';
    hidden.addCue(new VTTCue(0, 3, 'HIDDEN'));
    video.currentTime = 1.2;
  });
  await sample.waitForFunction(() => document.querySelector('video').textTracks[0].activeCues?.[0]?.startTime === 0.7);
  await refresh();
  await wait(() => document.querySelector('#moment').textContent.includes('不同时刻的光'));
  assert.equal((await list()).length, beforeVideo, 'preview must not save');
  await sample.evaluate(() => { document.querySelector('video').currentTime = 0; });
  await save();
  const moment = (await list()).find(item => item.id.startsWith('video-'));
  assert.equal(moment.kind, 'page');
  assert.equal(moment.title, 'Paper Lanterns');
  assert.equal(moment.url, videoPage);
  assert.equal(moment.text, '视频此刻 · 00:00:01\n不同时刻的光\n' + videoPage + '&t=1s\n\nVideo description');
  assert.equal(moment.note, '镜头顺序');
  assert.deepEqual(moment.tags, ['电影', '设计']);
  assert.doesNotMatch(JSON.stringify(moment), /base64|private|HIDDEN|INACTIVE/);
  await click('history');
  await panel.selectOption('#filter', 'video');
  await panel.fill('#query', '不同时刻');
  await wait(() => document.querySelectorAll('#items .row').length === 1);
  assert.match(await text('items'), /视频此刻/);
  assert.equal(errors.length, 0, errors.join('\n'));
  console.log('PASS automatic video timestamp, visible cues, frozen preview, safe URL, metadata and search');
  await click('back');
  const pixel = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
  const asset = 'https://assets.invalid/diagram.png';
  await browser.route(asset, route => route.fulfill({contentType:'image/png',body:Buffer.from(pixel.split(',')[1], 'base64')}));
  await openFixture('https://journal.invalid/paper', [
    '<meta name="author" content="Sam"><meta property="article:published_time" content="2025-01-02">',
    '<article><h2>Results</h2><p>Figure one</p><img alt="First chart" src="'+asset+'">',
    '<pre><code>if a &lt; b:\n    print(a)</code></pre><img src="'+pixel+'">',
    '<p>Missing asset</p><img src="https://assets.invalid/not-found.png"></article>'
  ].join(''));
  await refresh();
  await wait(() => document.querySelector('#count').textContent.includes('3 张图'));
  assert.equal(await panel.locator('#selection').isVisible(),false);
  assert.match(await text('byline'), /Sam.*2025-01-02/);
  await click('more');
  assert.equal(await panel.locator('#offline').isChecked(), true);
  await click('offline');
  assert.equal(await panel.locator('#offline').isChecked(), false);
  await click('offline');
  await panel.keyboard.press('Escape');
  assert.equal(await panel.locator('#preview pre').count(),1);
  assert.equal(await panel.locator('#preview .clip-image').count(),3);
  await panel.locator('#preview .clip-image img').first().click();
  await panel.locator('dialog[open]').waitFor();
  await panel.keyboard.press('Escape');
  await panel.setViewportSize({width:320, height:420});
  await panel.locator('main').evaluate(main => { main.scrollTop = main.scrollHeight; });
  assert.equal(await panel.evaluate(() => document.body.scrollWidth > innerWidth), false);
  assert.equal(await panel.evaluate(() => document.querySelector('#save').getBoundingClientRect().bottom <= innerHeight), true);
  await panel.keyboard.press('Meta+Enter');
  await wait(() => document.querySelector('#save').classList.contains('done'));
  assert.match(await text('hint'), /2 张图已离线保存，1 张仅保留链接/);
  const newest = (await list())[0];
  if (bridge) assert.doesNotMatch(newest.text, /base64/);
  await click('history');
  await panel.locator('#items .row').first().click();
  await wait(() => !document.querySelector('#detail').hidden);
  assert.equal(await text('detail-title'), newest.title);
  assert.equal(await panel.locator('#body img[src^="data:"]').count(), 2);
  assert.equal(await panel.locator('#body a[href$="not-found.png"]').count(), 1);
  assert.match(await text('body'), /    print\(a\)/);
  assert.equal(errors.length,0,errors.join('\n'));
  console.log('PASS one-click article, metadata, code, image zoom, offline readback and remote fallback');
  if (bridge) {
    assert.equal((await configure('Gemini', true)).ok, true);
    await browser.close();
    browser = await launch();
    browser.setDefaultTimeout(7500);
    await browser.route(/^https?:/, route => route.abort());
    sample = browser.pages()[0];
    const inspector = await browser.newPage();
    await inspector.goto(origin + 'tests/blank.html');
    assert.equal(await inspector.evaluate(async () => Object.keys(await chrome.storage.session.get()).length), 0);
    const restored = await inspector.evaluate(async () => {
      const deadline = Date.now() + 5000;
      do {
        const active = await chrome.scripting.getRegisteredContentScripts();
        if (active.some(script => script.id === 'personos-gemini')) return true;
        await new Promise(resolve => setTimeout(resolve, 100));
      } while (Date.now() < deadline);
      return false;
    });
    assert.ok(restored, 'a previously enabled watcher with existing permission must resume');
    await inspector.evaluate(() => {
      window.observed = [];
      chrome.storage.onChanged.addListener((changes, area) => {
        if (area === 'local' && changes.log) window.observed.push(changes.log.newValue[0]);
      });
    });
    const storedText = () => inspector.evaluate(async id => {
      const { sendLocal } = await import('../native.mjs');
      return (await sendLocal({ action:'get', id })).item.text;
    }, auto[0].id);
    await sample.bringToFront();
    await openFixture('https://gemini.google.com/app/test123',
      '<main><user-query>第二问</user-query><model-response>第二条回答</model-response></main>');
    await inspector.waitForFunction(() => window.observed[0]?.protectedHistory, null, {polling: 100});
    assert.equal(await storedText(), auto[0].text, 'the saved first exchange survives a virtualized subset');
    await sample.evaluate(() => {
      const main = document.querySelector('main');
      main.insertAdjacentHTML('afterbegin', '<user-query>提问</user-query><model-response>回答</model-response>');
      main.insertAdjacentHTML('beforeend', '<user-query>第三问</user-query><model-response>第三个答案</model-response>' +
        '<button aria-label="Stop generating">Stop</button>');
    });
    await sample.waitForTimeout(2850);
    assert.equal(await storedText(), auto[0].text, 'the stop button blocks automatic replacement');
    await sample.evaluate(() => document.querySelector('button').remove());
    await inspector.waitForFunction(() => window.observed.at(-1)?.ok, null, {polling: 100});
    const extended = await storedText();
    assert.ok(extended.startsWith(auto[0].text));
    assert.match(extended, /第三个答案/);
    console.log('PASS real restart, virtualized subset protection, streaming stop button, later safe append');
  }
} finally {
  await browser?.close();
  await rm(scratch, { force: true, recursive: true, maxRetries: 3 });
}
