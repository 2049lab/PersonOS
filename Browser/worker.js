import { autoDecision, dialogueRequest, digest, displayKind, isThread, safeURL, sites, sourceFor } from './core.mjs';
import { sendLocal } from './native.mjs';

const panelURL = chrome.runtime.getURL('panel.html');

async function openPanel(tab) {
  if (chrome.sidePanel?.open) {
    try {
      await chrome.sidePanel.open({ windowId: tab.windowId });
      chrome.runtime.sendMessage({ op: 'refresh', windowId: tab.windowId }).catch(() => {});
      return;
    } catch { /* Chromium forks can expose the API without implementing it. */ }
  }
  await chrome.windows.create({
    type: 'popup', width: 405, height: 740,
    url: panelURL + '?tab=' + tab.id + '&window=' + tab.windowId
  });
}
chrome.action.onClicked.addListener(openPanel);

async function activeTab(target) {
  const [tab] = await chrome.tabs.query({ active: true, windowId: target.windowId });
  if (!tab || (target.tabId && target.tabId !== tab.id))
    throw new Error('页面已切换，请在目标页面重新点击 PersonOS');
  if (tab.incognito) throw new Error('隐私窗口不支持剪藏');
  if (!tab.url) throw new Error('点击浏览器工具栏中的 PersonOS 图标，授权读取当前页面');
  safeURL(tab.url);
  return tab;
}

async function readPage(tab, onlyTranscript = false) {
  const target = { tabId: tab.id };
  const source = sourceFor(tab.url);
  try {
    await chrome.scripting.executeScript({ target, files: ['extract.js'] });
    const [{ result }] = await chrome.scripting.executeScript({
      target, func: options => globalThis.personOSRead(options),
      args: [{ source, thread: isThread(tab.url), onlyTranscript }]
    });
    if (result && result.url === tab.url) return {
      ...result, source, url: safeURL(result.url), tabId: tab.id,
      title: result.title || new URL(tab.url).hostname
    };
  } catch { throw new Error('无法读取此页，请在可访问的网页中点击 PersonOS 图标'); }
  throw new Error('页面发生了变化，请刷新预览');
}

async function screenshot(target) {
  const before = await activeTab(target);
  if (safeURL(before.url) !== target.url) throw new Error('当前页已改变，请刷新后截图');
  const image = await chrome.tabs.captureVisibleTab(before.windowId, { format: 'jpeg', quality: 92 });
  const after = await activeTab(target);
  if (before.id !== after.id || before.url !== after.url) throw new Error('页面发生了变化，截图已取消');
  return image;
}

// Injected once, in the top frame only, on an explicit click in the panel.
function readVideoMoment() {
  const candidates = [];
  for (const video of document.querySelectorAll('video')) {
    if (!video.readyState || !Number.isFinite(video.currentTime) ||
        !video.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) continue;
    const r = video.getBoundingClientRect();
    const w = Math.min(innerWidth, r.right) - Math.max(0, r.left);
    const h = Math.min(innerHeight, r.bottom) - Math.max(0, r.top);
    if (w > 0 && h > 0) candidates.push({ video, area: w * h });
  }
  candidates.sort((a, b) => Number(a.video.paused) - Number(b.video.paused) || b.area - a.area);
  const video = candidates[0]?.video;
  if (!video) return null;
  const seconds = Math.floor(Math.max(0, video.currentTime));
  const lines = new Set();
  for (const track of video.textTracks) {
    if (track.mode !== 'showing' || !['subtitles', 'captions'].includes(track.kind)) continue;
    for (const cue of track.activeCues || []) {
      const line = cue.getCueAsHTML?.().textContent.trim();
      if (line) lines.add(line);
    }
  }
  return { seconds, caption: [...lines].join('\n'), title: document.title.trim(), url: location.href };
}

async function videoMoment(target) {
  const before = await activeTab(target);
  if (safeURL(before.url) !== target.url) throw new Error('当前页已改变，请刷新后再试');
  const [{ result }] = await chrome.scripting.executeScript({
    target: { tabId: before.id }, func: readVideoMoment
  });
  const after = await activeTab(target);
  if (before.url !== after.url || (result && result.url !== before.url))
    throw new Error('页面发生了变化，请刷新后再试');
  if (!result) throw new Error('未找到可见视频。请让视频出现在当前页面，播放后再试。');
  const { seconds, caption, title } = result;
  const time = [Math.floor(seconds / 3600), Math.floor(seconds / 60) % 60, seconds % 60]
    .map(n => String(n).padStart(2, '0')).join(':');
  const lines = ['视频此刻 · ' + time];
  if (caption) lines.push(caption);
  const url = new URL(target.url);
  const id = url.searchParams.get('v');
  if (/^https:\/\/(www\.|m\.)?youtube\.com$/.test(url.origin) && url.pathname === '/watch' &&
      id && /^[\w-]{11}$/.test(id)) lines.push('https://www.youtube.com/watch?v=' + id + '&t=' + seconds + 's');
  return { title, time, hasCaption: !!caption, text: lines.join('\n') };
}

async function markSelection(tabId, quote) {
  const target = { tabId };
  await chrome.scripting.executeScript({
    target,
    func: exact => {
      const selection = getSelection();
      if (!globalThis.CSS?.highlights || !selection?.rangeCount || selection.toString().trim() !== exact) return;
      const mark = CSS.highlights.get('personos-quote') || new Highlight();
      mark.add(selection.getRangeAt(0).cloneRange());
      CSS.highlights.set('personos-quote', mark);
    },
    args: [quote]
  });
  await chrome.scripting.insertCSS({
    target, css: '::highlight(personos-quote) { background-color: #ffe27a; color: #292413 }'
  });
}

// The activity log contains operation metadata only. Contents stay in PersonOS.
let logWrite = Promise.resolve();
function log(kind, source, ok, protectedHistory = false) {
  logWrite = logWrite.catch(() => {}).then(async () => {
    const { log = [] } = await chrome.storage.local.get('log');
    log.unshift({ at: Date.now(), kind, source: Object.hasOwn(sites, source) ? source : '', ok, protectedHistory });
    await chrome.storage.local.set({ log: log.slice(0, 40) });
  });
  return logWrite;
}

async function save(fields) {
  try {
    const request = fields.kind === 'conversation' ? dialogueRequest(fields) : { ...fields, action: 'save' };
    const result = await sendLocal({ ...request, url: safeURL(fields.url) });
    await log(displayKind(fields), fields.source, true).catch(() => {});
    return result;
  } catch (error) {
    await log(displayKind(fields), fields.source, false).catch(() => {});
    throw error;
  }
}

const scriptId = site => 'personos-' + site.toLowerCase();
const permissionFor = site => site === 'bookmarks'
  ? { permissions: ['bookmarks'] } : { origins: sites[site] };

function registerWatcher(site) {
  return chrome.scripting.registerContentScripts([{
    id: scriptId(site), matches: sites[site], js: ['watch.js'], runAt: 'document_idle',
    allFrames: false, persistAcrossSessions: true
  }]);
}

// Some unpacked extension reloads discard dynamic registrations. A saved
// switch alone is never enough to grant or restore missing browser access.
async function restoreWatchers() {
  const switches = await chrome.storage.local.get(Object.keys(sites).map(scriptId));
  for (const site of Object.keys(sites)) {
    const id = scriptId(site);
    if (switches[id] !== true) continue;
    await navigator.locks.request(id, async () => {
      if (!(await chrome.storage.local.get(id))[id]) return;
      if (!await chrome.permissions.contains(permissionFor(site))) {
        await chrome.storage.local.remove(id);
        return;
      }
      if (!(await chrome.scripting.getRegisteredContentScripts({ ids: [id] })).length)
        await registerWatcher(site);
    });
  }
}
chrome.runtime.onInstalled.addListener(restoreWatchers);
chrome.runtime.onStartup.addListener(restoreWatchers);

async function currentSettings() {
  const settings = {};
  const registered = await chrome.scripting.getRegisteredContentScripts();
  for (const site of Object.keys(sites)) {
    settings[site] = registered.some(script => script.id === scriptId(site)) &&
      await chrome.permissions.contains(permissionFor(site));
  }
  settings.bookmarks = !!(await chrome.storage.local.get('bookmarks')).bookmarks &&
    await chrome.permissions.contains(permissionFor('bookmarks'));
  return settings;
}

async function configure(site, enabled) {
  if (site !== 'bookmarks' && !Object.hasOwn(sites, site)) throw new Error('未知来源');
  const permission = permissionFor(site);
  if (enabled && !await chrome.permissions.contains(permission))
    throw new Error('未授予浏览器权限');
  if (site === 'bookmarks') {
    await chrome.storage.local.set({ bookmarks: enabled });
    if (enabled) subscribeBookmarks();
  } else {
    const id = scriptId(site);
    await navigator.locks.request(id, async () => {
      if (!enabled) await chrome.storage.local.remove(id);
      if ((await chrome.scripting.getRegisteredContentScripts({ ids: [id] })).length)
        await chrome.scripting.unregisterContentScripts({ ids: [id] });
      if (enabled) {
        await registerWatcher(site);
        await chrome.storage.local.set({ [id]: true });
      }
    });
    if (enabled) {
      // Start only the page already in the foreground. Other tabs wait for reload.
      for (const tab of await chrome.tabs.query({ active: true, lastFocusedWindow: true })) {
        if (!tab.incognito && sourceFor(tab.url) === site)
          await chrome.scripting.executeScript({ target: { tabId: tab.id }, files: ['watch.js'] }).catch(() => {});
      }
    }
  }
  if (!enabled) {
    try { await chrome.permissions.remove(permission); }
    catch {
      // An enterprise policy or required grant may prevent revocation. The
      // watcher is already unregistered and all automatic saves are disabled.
      return { warning: '自动保存已关闭。浏览器仍保留权限，可在扩展管理中检查。' };
    }
  }
}

function subscribeBookmarks() {
  if (chrome.bookmarks && !chrome.bookmarks.onCreated.hasListener(createdBookmark))
    chrome.bookmarks.onCreated.addListener(createdBookmark);
}

async function createdBookmark(bookmarkId, bookmark) {
  if (!bookmark.url || !/^https?:\/\//i.test(bookmark.url)) return;
  try {
    if (!(await currentSettings()).bookmarks) return;
    const url = safeURL(bookmark.url);
    await save({
      id: 'bookmark-' + await digest(url), kind: 'bookmark', url,
      title: bookmark.title || new URL(url).hostname, text: bookmark.title || url, source: '浏览器书签'
    });
  } catch { /* The log reports a failed native save. Do not persist an unsent URL. */ }
}
subscribeBookmarks();

async function syncThread(sender) {
  const tab = sender.tab;
  if (sender.frameId !== 0 || !tab?.active || tab.incognito || sender.url !== tab.url)
    return {};
  const source = sourceFor(sender.url);
  if (!source || !(await currentSettings())[source]) return { inactive: true };
  if (!isThread(sender.url)) return {};
  const id = 'thread-' + await digest(safeURL(tab.url));
  // Serialize tabs showing the same thread. Every changed snapshot is checked
  // against the Mac's actual copy, including on first use after a restart.
  return navigator.locks.request(id, async () => {
    const data = await readPage(tab, true);
    if (autoDecision(data) === 'wait') return {};
    const hash = await digest(data.text);
    if ((await chrome.storage.session.get(id))[id]?.hash === hash) return {};

    let prior;
    try {
      const reply = await sendLocal({ action: 'get', id });
      prior = reply.item?.id === id ? reply.item : null;
    } catch (error) {
      // v1 sends a localized missing-item error. Other errors never grant
      // permission to replace an unreadable conversation.
      if (error.code !== 'not_found' && error.message !== '没有找到这条剪藏') {
        await log('conversation', source, false);
        throw error;
      }
    }
    const decision = autoDecision(data, prior);
    if (decision === 'protected') {
      // Store only a fingerprint. Do not expose URLs or message contents in the log.
      const state = (await chrome.storage.session.get(id))[id];
      if (state?.blocked !== hash) {
        await log('conversation', source, false, true);
        await chrome.storage.session.set({ [id]: { ...state, blocked: hash } });
      }
      return {};
    }
    if (decision === 'save') {
      // The model may have resumed streaming while the native host was reading.
      const verify = await readPage(tab, true);
      if (verify.text !== data.text || autoDecision(verify) === 'wait') return {};
      const latest = await chrome.tabs.get(tab.id);
      if (!latest.active || latest.url !== tab.url || !(await currentSettings())[source]) return {};
      await save({ id, kind: 'conversation', source, url: data.url, title: data.title, text: data.text, messages: data.messages });
    }
    await chrome.storage.session.set({ [id]: { hash } });
    return {};
  });
}

async function handle(request, sender) {
  if (sender.id !== chrome.runtime.id) throw new Error('无效来源');
  if (request.op === 'threadChanged') return syncThread(sender);
  if (sender.url?.split('?')[0] !== panelURL) throw new Error('请从 PersonOS 侧栏操作');
  switch (request.op) {
    case 'read': return readPage(await activeTab(request.target));
    case 'screen': return screenshot(request.target);
    case 'video': return videoMoment(request.target);
    case 'settings': return currentSettings();
    case 'configure': return configure(request.site, request.enabled === true);
    case 'save': {
      const result = await save(request.fields);
      if (request.fields.kind === 'highlight' && request.tabId)
        await markSelection(request.tabId, request.fields.text).catch(() => {});
      return result;
    }
    case 'ping': return sendLocal({ action: 'ping' });
    case 'list': return sendLocal({ action: 'list' });
    case 'get': return sendLocal({ action: 'get', id: request.id });
    case 'open': return sendLocal({ action: 'open', id: request.id });
    default: throw new Error('未知操作');
  }
}

chrome.runtime.onMessage.addListener((request, sender, reply) => {
  handle(request, sender).then(value => reply({ ok: true, value }), error =>
    reply({ ok: false, error: error.message }));
  return true;
});
