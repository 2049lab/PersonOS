import { labels, sites, splitTags, filterHistory, displayKind } from './core.mjs';

const $ = id => document.getElementById(id);
const glyphs = {
  back: 'M15 5l-7 7 7 7',
  history: 'M3 5v5h5 M3 10a9 9 0 1 1 1 7 M12 7v5l3 2',
  refresh: 'M20 3v6h-6 M4 21v-6h6 M4 9a8.5 8.5 0 0 1 16 0 M4 15a8.5 8.5 0 0 0 16 0',
  settings: 'M3 6h4m4 0h10 M3 12h10m4 0h4 M3 18h4m4 0h10 M7 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0 M13 12a2 2 0 1 0 4 0 2 2 0 1 0-4 0 M7 18a2 2 0 1 0 4 0 2 2 0 1 0-4 0',
  pen: 'M14 5l5 5 M5 14l12-12 5 5-12 12H5z M3 22h17',
  tag: 'M3 3h9l10 10-9 9L3 12z M8 8h.1',
  screen: 'M8 4H4v4m0 8v4h4m8 0h4v-4m0-8V4h-4 M8 8h8v8H8z',
  video: 'M3 5h18v14H3z M10 9l5 3-5 3z',
  save: 'M6 3h12v18l-6-4-6 4z M9 8h6',
  check: 'M4 12l5 5L20 6',
  page: 'M5 3h9l5 5v13H5z M14 3v5h5 M9 12h6m-6 4h4',
  conversation: 'M3 5h18v12H9l-6 4z M7 9h10m-10 4h6',
  search: 'M19 10a8 8 0 1 1-16 0 8 8 0 1 1 16 0 M16 16l5 5',
  arrow: 'M6 18L18 6 M7 6h11v11',
  pulse: 'M2 13h5l4-10 4 18 3-8h4'
};

function icon(name) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  const path = document.createElementNS(svg.namespaceURI, 'path');
  path.setAttribute('d', glyphs[name] || glyphs.page);
  for (const [k, v] of Object.entries({viewBox:'0 0 24 24', fill:'none', stroke:'currentColor',
    'stroke-width':'1.7', 'stroke-linejoin':'round', 'stroke-linecap':'round', 'aria-hidden':'true'}))
    svg.setAttribute(k, v);
  svg.append(path);
  return svg;
}

for (const node of document.querySelectorAll('[data-icon]')) {
  node.prepend(icon(node.dataset.icon));
  if (node.title) node.setAttribute('aria-label', node.title);
}
function node(type, value, cls = '') {
  const el = document.createElement(type);
  el.textContent = value;
  el.className = cls;
  return el;
}
function notice(message = '') {
  $('notice').textContent = message;
  $('notice').hidden = !message;
}
async function call(op, args = {}) {
  const result = await chrome.runtime.sendMessage({ op, ...args });
  if (!result?.ok) throw new Error(result?.error || '扩展连接中断，请重新打开侧栏');
  return result.value;
}

const params = new URLSearchParams(location.search);
const target = { tabId: Number(params.get('tab')), windowId: Number(params.get('window')) ||
  (await chrome.windows.getCurrent()).id };
let current, savedId, screenshot, history = [], mode = 'full', expanded = false, busy = false;
let video, capturing = false;
let view = 'home', previous = 'home', generation = 0, connected = false;

function navigate(page) {
  notice();
  if (page === 'detail') previous = view;
  view = page;
  for (const s of document.querySelectorAll('main > section')) s.hidden = s.id !== page;
  document.querySelector('main').scrollTop = 0;
  $('name').textContent = ({
    home: 'PersonOS', archive: '剪藏历史', preferences: '自动保存', activity: '保存日志', detail: '剪藏详情'
  })[page];
  $('logo').hidden = page !== 'home';
  $('back').hidden = page === 'home';
  $('refresh').hidden = page !== 'home';
  $('history').hidden = page === 'archive';
  $('settings').hidden = page === 'preferences';
}

function state(label, style = '') {
  $('status').textContent = label;
  $('status').className = 'dim ' + style;
}

async function connect() {
  try {
    const info = await call('ping');
    connected = info.enabled !== false;
    state(connected ? '本机已连接' : '已暂停', connected ? 'good' : 'bad');
    if (!connected) notice('浏览器连接已暂停，可在 PersonOS 中恢复');
  } catch (error) {
    connected = false;
    state('未连接', 'bad');
    notice(error.message);
  }
  updateButton();
}

function updateButton() {
  const button = $('save');
  button.disabled = !current || busy || capturing;
  button.classList.toggle('done', !!savedId);
  button.replaceChildren(icon(savedId ? 'check' : 'save'), busy ? '正在保存…' :
    savedId ? '已保存 · 在 PersonOS 中查看' : connected ? '保存到这台 Mac' : '重新连接 PersonOS');
}
function updatePreview() {
  const thread = current.messages.length && mode === 'full';
  const preview = $('preview');
  const text = mode === 'quote' ? current.quote.text : mode === 'video' ? video.text : current.text;
  $('title').textContent = mode === 'video' && video.title ? video.title : current.title;
  $('count').textContent = mode === 'video' ? (video.hasCaption ? '当前字幕' : '时间点') :
    mode === 'screen' ? '可见区域' : thread ?
    current.messages.length + ' 条消息' : text.length.toLocaleString() + ' 字符';
  $('screen-preview').hidden = mode !== 'screen';
  preview.hidden = mode === 'screen';
  preview.classList.toggle('expanded', expanded);
  preview.replaceChildren();
  if (thread && expanded) {
    for (const message of current.messages) preview.append(node('strong', message.role), message.text);
  } else preview.textContent = (expanded ? text : text.slice(0, 420)) || '本页没有可读取的正文，将保存标题和链接';
  $('expand').hidden = mode === 'screen' || (!thread && text.length <= 60);
  $('expand').textContent = expanded ? '收起' : thread ? '查看消息' : '展开正文';
  $('hint').textContent = ({
    screen: '仅保存截图预览中的可见区域',
    video: '再点「视频」可更新时间点，不保存音视频',
    quote: '保留选中文字、批注和原文链接',
    full: thread ? '按说话人保存已加载的消息。自动保存可在右上角设置中开启。' : '保留正文、标题和原文链接'
  })[mode];
  for (const id of ['full', 'quote', 'video', 'screen']) $(id).setAttribute('aria-pressed', mode === id);
  updateButton();
}

function chooseMode(next) {
  generation++;
  capturing = false;
  mode = next;
  savedId = null;
  expanded = false;
  updatePreview();
}

async function read(nextMode) {
  if (busy) return;
  const seq = ++generation;
  capturing = false;
  const old = current;
  notice();
  try {
    const page = await call('read', { target });
    if (seq !== generation) return;
    if (old && (old.url !== page.url || old.tabId !== page.tabId)) {
      $('note').value = '';
      $('tags').value = '';
    }
    current = page;
    video = null;
    screenshot = null;
    $('screen-preview').removeAttribute('src');
    $('site').textContent = page.source || new URL(page.url).hostname;
    $('full').replaceChildren(icon(page.messages.length ? 'conversation' : 'page'), page.messages.length ? '对话' : '网页');
    $('blocked').hidden = true;
    $('compose').hidden = false;
    chooseMode(page.quote && nextMode !== 'full' ? 'quote' : 'full');
    if (!page.quote && nextMode === 'quote') notice('先在网页上选中一段文字，再点击「选区」');
  } catch (error) {
    if (seq !== generation) return;
    current = null;
    $('note').value = $('tags').value = '';
    $('compose').hidden = true;
    $('blocked').hidden = false;
    $('reason').textContent = error.message;
  }
}

async function capture(next) {
  if (!current || busy) return;
  const page = current;
  const seq = ++generation;
  capturing = true;
  updateButton();
  try {
    notice();
    const result = await call(next, { target: { ...target, tabId: page.tabId, url: page.url } });
    if (page !== current || seq !== generation) return;
    if (next === 'video') video = result;
    else {
      screenshot = result;
      $('screen-preview').src = result;
    }
    chooseMode(next);
  } catch (error) {
    if (seq === generation) notice(error.message);
  } finally {
    if (seq === generation) { capturing = false; updateButton(); }
  }
}

async function save() {
  if (busy || capturing || !current) return;
  if (savedId) return openMac(savedId);
  notice();
  if (!connected) {
    await connect();
    // A click on "Reconnect" never also saves a page.
    if (connected) await loadHistory();
    return;
  }
  const page = current;
  const kind = mode === 'video' ? 'page' : mode === 'quote' ? 'highlight' : mode === 'screen' ? 'screenshot'
    : page.messages.length ? 'conversation' : 'page';
  const fields = {
    id: (mode === 'video' ? 'video-' : '') + crypto.randomUUID(), kind,
    source: page.source || new URL(page.url).hostname,
    title: mode === 'video' && video.title ? video.title : page.title,
    url: page.url, note: $('note').value.trim(), tags: splitTags($('tags').value),
    text: mode === 'video' ? video.text : mode === 'quote' ? page.quote.text : mode === 'screen' ? '' : page.text
  };
  if (fields.tags.length > 20 || fields.tags.some(x => x.length > 60))
    return notice('最多添加 20 个标签，每个标签不超过 60 个字符');
  if (kind === 'conversation') fields.messages = page.messages;
  if (mode === 'screen') fields.image = screenshot;
  if (mode === 'quote') fields.anchor = page.quote.anchor;
  busy = true;
  updateButton();
  try {
    const result = await call('save', { fields, tabId: page.tabId });
    if (current === page) savedId = result.id;
    await loadHistory();
  } catch (error) {
    await connect();
    notice(error.message);
  } finally {
    busy = false;
    updateButton();
  }
}

const date = ms => ms ? new Date(ms).toLocaleString('zh-CN', {
  month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit'
}) : '';
const sourceLabel = item => [item.source, labels[displayKind(item)]].filter(Boolean).join(' · ');
function row(item) {
  const entry = node('button', '', 'row');
  const thumb = node('span', '', 'thumb');
  thumb.append(icon(({ highlight: 'pen', screenshot: 'screen', bookmark: 'save' })[item.kind] || displayKind(item)));
  const meta = node('span', '', 'meta');
  meta.append(node('span', item.title || item.url), node('span', sourceLabel(item) + '  ' + date(item.updatedAt), 'dim'));
  entry.append(thumb, meta);
  entry.onclick = () => showItem(item);
  return entry;
}
function renderHistory() {
  const items = filterHistory(history, $('query').value, $('filter').value);
  $('results').textContent = items.length + ' 条记录';
  $('items').replaceChildren(...items.map(row));
  $('recent-list').replaceChildren(...history.slice(0, 4).map(row));
  if (!items.length) $('items').append(node('p', history.length ? '没有匹配的剪藏' : '暂时没有剪藏'));
  if (!history.length) $('recent-list').append(node('p', connected ? '保存后会在这里显示' : '连接 PersonOS 后可查看', 'dim'));
}
async function loadHistory() {
  if (connected) {
    try { history = (await call('list')).items || []; }
    catch (error) { history = []; notice(error.message); }
  } else history = [];
  renderHistory();
}
async function showItem(item) {
  try {
    const data = (await call('get', { id: item.id })).item;
    navigate('detail');
    $('date').textContent = date(data.updatedAt);
    $('detail-title').textContent = data.title;
    $('detail-site').textContent = sourceLabel(data);
    $('detail-note').textContent = data.note;
    $('detail-note').hidden = !data.note;
    $('detail-tags').textContent = (data.tags || []).map(t => '#' + t).join('  ');
    $('body').textContent = data.kind === 'screenshot' ? '截图保存在这台 Mac，打开 PersonOS 查看。' : data.text || data.url;
    $('open-item').onclick = () => openMac(data.id);
  } catch (error) { notice(error.message); }
}
async function openMac(id) {
  try { await call('open', { id }); }
  catch (error) { notice(error.message); }
}

async function preferences() {
  navigate('preferences');
  try {
    const settings = await call('settings');
    $('providers').replaceChildren();
    $('bookmark-setting').replaceChildren();
    for (const site of [...Object.keys(sites), 'bookmarks']) {
      const bookmark = site === 'bookmarks';
      const label = node('label', bookmark ? '自动保存新增书签' : site, 'option');
      const toggle = document.createElement('input');
      toggle.type = 'checkbox';
      toggle.setAttribute('role', 'switch');
      toggle.checked = !!settings[site];
      toggle.onchange = async () => {
        const enabled = toggle.checked;
        toggle.disabled = true;
        notice();
        try {
          const permission = bookmark ? { permissions: ['bookmarks'] } : { origins: sites[site] };
          if (enabled && !await chrome.permissions.request(permission))
            throw new Error('未授权，自动保存保持关闭');
          const result = await call('configure', { site, enabled });
          if (result?.warning) notice(result.warning);
        } catch (error) {
          toggle.checked = !enabled;
          notice(error.message);
        } finally { toggle.disabled = false; }
      };
      label.append(toggle);
      $(bookmark ? 'bookmark-setting' : 'providers').append(label);
    }
  } catch (error) { notice(error.message); }
}

async function activity() {
  navigate('activity');
  const { log = [] } = await chrome.storage.local.get('log');
  $('logs').replaceChildren(...log.map(event => {
    const line = node('div', '', 'line record');
    const text = node('div', sourceLabel(event));
    text.append(node('div', date(event.at), 'dim'));
    const status = event.protectedHistory ? '已保留原记录，可手动另存' : event.ok ? '已保存' : '保存失败';
    line.append(text, node('span', status, event.ok ? 'good' : 'bad'));
    return line;
  }));
  if (!log.length) $('logs').append(node('p', '还没有保存记录'));
}

$('open').onclick = () => openMac();
$('settings').onclick = preferences;
$('log').onclick = activity;
$('history').onclick = $('all').onclick = async () => {
  navigate('archive');
  $('query').focus();
  await loadHistory();
};
$('back').onclick = () => navigate(view === 'detail' ? previous : 'home');
$('refresh').onclick = async () => { await read(); await connect(); await loadHistory(); };
$('expand').onclick = () => { expanded = !expanded; updatePreview(); };
$('query').oninput = $('filter').onchange = renderHistory;
$('note').oninput = $('tags').oninput = () => { savedId = null; updateButton(); };
$('quote').onclick = () => read('quote');
$('full').onclick = () => chooseMode('full');
$('video').onclick = () => capture('video');
$('screen').onclick = () => capture('screen');
$('save').onclick = save;
function refreshPage() {
  if (view === 'home') read();
}
chrome.runtime.onMessage.addListener(msg => {
  if (msg.op === 'refresh' && msg.windowId === target.windowId) {
    navigate('home');
    read();
  }
});
chrome.tabs.onActivated.addListener(tab => {
  if (tab.windowId === target.windowId) refreshPage();
});
chrome.tabs.onUpdated.addListener((id, changes, tab) => {
  if (tab.active && tab.windowId === target.windowId && changes.status === 'complete') refreshPage();
});
chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !changes.log) return;
  if (view === 'activity') activity();
  if (changes.log.newValue?.[0]?.ok && !busy) {
    loadHistory();
    if (view === 'home' && current?.source && mode === 'full' && !expanded &&
        !$('note').value && !$('tags').value && !savedId) read();
  }
});
await read();
await connect();
await loadHistory();
