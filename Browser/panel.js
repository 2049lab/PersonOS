import { labels, sites, splitTags, filterHistory, displayKind } from './core.mjs';
import { imageOrigins } from './images.mjs';

const $ = id => document.getElementById(id);
const glyphs = {
  back: 'M15 5l-7 7 7 7',
  history: 'M3 5v5h5 M3 10a9 9 0 1 1 1 7 M12 7v5l3 2',
  refresh: 'M20 3v6h-6 M4 21v-6h6 M4 9a8.5 8.5 0 0 1 16 0 M4 15a8.5 8.5 0 0 0 16 0',
  settings: 'M3 6h4m4 0h10 M3 12h10m4 0h4 M3 18h4m4 0h10 M7 6a2 2 0 1 0 4 0 2 2 0 1 0-4 0 M13 12a2 2 0 1 0 4 0 2 2 0 1 0-4 0 M7 18a2 2 0 1 0 4 0 2 2 0 1 0-4 0',
  pen: 'M14 5H6a3 3 0 0 0-3 3v10a3 3 0 0 0 3 3h10a3 3 0 0 0 3-3v-7 M9 12.5l9.3-9.3a1.9 1.9 0 0 1 2.7 2.7l-9.3 9.3-3.7 1z',
  tag: 'M3 5a2 2 0 0 1 2-2h6.2a3 3 0 0 1 2.1.88l7.1 7.1a2.65 2.65 0 0 1 0 3.75l-5.65 5.65a2.65 2.65 0 0 1-3.75 0l-7.1-7.1A3 3 0 0 1 3 11.2z M9.2 8A1.2 1.2 0 1 1 6.8 8a1.2 1.2 0 0 1 2.4 0',
  photo: 'M5 4h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2z M3 17l5-5 4 4 3-3 6 6 M16 9a1 1 0 1 0-2 0 1 1 0 1 0 2 0',
  web: 'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0M3 12h18M12 3c5 4 5 14 0 18-5-4-5-14 0-18',
  screen: 'M8 4H4v4m0 8v4h4m8 0h4v-4m0-8V4h-4 M8 8h8v8H8z',
  more: 'M5 12h.5 M12 12h.5 M19 12h.5',
  save: 'M5 5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2v15.5L12 16l-7 4.5z',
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
let current, savedId, screenshot, history = [], mode = 'full', busy = false;
let capturing = false, connecting = true, reading = false;
const main = document.querySelector('main');
const positions = {};
const editors = {annotate:'note', tag:'tags'};

function editField(active) {
  for (const [button, field] of Object.entries(editors)) {
    $(field).hidden = field !== active;
    $(button).setAttribute('aria-expanded', String(field === active));
  }
  if (active) $(active).focus();
}

function syncActions() {
  $('actions').hidden = view !== 'home' || !current;
  $('detail-tools').hidden = view !== 'detail';
  $('recent').hidden = !!current || !history.length;
}
let view = 'home', previous = 'home', generation = 0, connected = false;
let listRequest = 0, detailRequest = 0;

function navigate(page) {
  detailRequest++;
  notice();
  if (page === 'detail') previous = view;
  positions[view] = main.scrollTop;
  view = page;
  for (const s of document.querySelectorAll('main > section')) s.hidden = s.id !== page;
  main.scrollTop = page === 'detail' ? 0 : positions[page] || 0;
  syncActions();
  $('name').textContent = ({
    home: 'PersonOS', archive: '剪藏历史', preferences: '自动保存', activity: '保存日志', detail: '剪藏详情'
  })[page];
  $('brand').hidden = page !== 'home';
  $('name').hidden = page === 'home';
  $('back').hidden = page === 'home';
  $('refresh').hidden = page !== 'home';
  $('history').hidden = page === 'archive';
  $('screen').hidden = page !== 'home';
  $('settings').hidden = page === 'preferences';
  $('log').hidden = page === 'activity';
}

function state(label, style = '') {
  $('status').textContent = label;
  $('status').className = 'dim ' + style;
}

async function connect() {
  connecting = true;
  updateButton();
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
  connecting = false;
  updateButton();
}

function updateButton() {
  const button = $('save');
  button.disabled = !current || busy || reading || capturing || connecting;
  for (const key of ['note','tags','offline','quote','screen','full','refresh']) $(key).disabled = busy || (reading && ['quote', 'screen', 'full'].includes(key));
  for (const [key, field] of Object.entries(editors)) {
    $(key).classList.toggle('filled', !!$(field).value.trim());
  }
  button.classList.toggle('done', !!savedId);
  const action = busy ? '剪藏中…' : savedId ? '已剪藏' : connecting ? '连接中…' : connected ? '剪藏' : '重新连接';
  button.title = savedId ? '在 PersonOS 中查看' : action + '（⌘ Return）';
  button.setAttribute('aria-label', savedId ? '已剪藏，在 PersonOS 中查看' : action);
  button.replaceChildren(icon(savedId ? 'check' : 'save'), action);
  if (connected && !busy && !savedId) button.append(node('kbd', '⌘↵'));
}

function byline(article) {
  if (!article) return '';
  return [article.author, article.published?.match(/^\d{4}-\d\d-\d\d/)?.[0]].filter(Boolean).join('  ·  ');
}

function hint(text) {
  $('hint').textContent = text;
  $('hint').hidden = !text;
}

function updatePreview() {
  const thread = current.messages.length && mode === 'full';
  const article = mode === 'full' && current.article;
  const pictures = article?.images || [];
  const preview = $('preview');
  const text = mode === 'quote' ? current.quote.text : current.text;
  const body = mode === 'full' && current.moment ? text.slice(current.moment.length).trimStart() : text;
  $('title').textContent = current.title;
  $('count').textContent = mode === 'screen' ? '可见区域' : thread ? current.messages.length + ' 条消息'
    : [article ? current.characters && current.characters.toLocaleString() + ' 字' : text.length.toLocaleString() + ' 字符',
       pictures.length && pictures.length + ' 张图'].filter(Boolean).join(' · ');
  $('byline').textContent = byline(article);
  $('byline').hidden = !$('byline').textContent;
  $('moment').hidden = !current.moment || mode !== 'full';
  $('moment').textContent = current.moment || '';
  $('screen-preview').hidden = mode !== 'screen';
  $('selection').hidden = !current.quote || mode === 'screen';
  $('quote').checked = mode === 'quote';
  $('full').hidden = mode !== 'screen';
  preview.hidden = mode === 'screen';
  preview.classList.remove('clip-body');
  preview.replaceChildren();
  if (thread) {
    for (const message of current.messages) {
      const turn = node('div', '', 'turn');
      turn.append(node('strong', message.role), message.text);
      preview.append(turn);
    }
  } else if (article) {
    clipReader.render(preview, body, pictures);
  } else if (mode !== 'screen') {
    preview.textContent = body || (current.moment ? '' : '本页没有可读取的正文，将保存标题和链接');
  }
  positions.home = 0;
  if (view === 'home') main.scrollTop = 0;
  syncActions();
  if (!savedId) hint(mode === 'screen' ? '仅保存当前可见区域' : current.degraded && mode === 'full'
    ? '未能提取文章格式，本次仅保存文字和链接' : '');
  updateButton();
}

function chooseMode(next) {
  generation++;
  reading = false;
  $('loading').hidden = true;
  capturing = false;
  mode = next;
  savedId = null;
  updatePreview();
}

async function read() {
  if (busy) return;
  const seq = ++generation;
  capturing = false;
  const old = current;
  reading = true;
  updateButton();
  notice();
  try {
    const page = await call('read', { target });
    if (seq !== generation) return;
    if (!old || old.url !== page.url || old.tabId !== page.tabId) {
      editField();
      $('note').value = '';
      $('tags').value = '';
    }
    current = page;
    screenshot = null;
    $('screen-preview').removeAttribute('src');
    $('site').textContent = page.article?.site || page.source || new URL(page.url).hostname;
    $('site').title = page.url;
    $('blocked').hidden = true;
    $('compose').hidden = false;
    chooseMode('full');
  } catch (error) {
    if (seq !== generation) return;
    current = null;
    $('note').value = $('tags').value = '';
    $('compose').hidden = true;
    $('blocked').hidden = false;
    $('reason').textContent = error.message;
    syncActions();
  } finally {
    if (seq === generation) {
      reading = false;
      $('loading').hidden = true;
      updateButton();
    }
  }
}

async function capture() {
  if (!current || busy) return;
  const page = current;
  const seq = ++generation;
  capturing = true;
  updateButton();
  try {
    notice();
    const result = await call('screen', { target: { ...target, tabId: page.tabId, url: page.url } });
    if (page !== current || seq !== generation) return;
    screenshot = result;
    $('screen-preview').src = screenshot;
    chooseMode('screen');
  } catch (error) {
    if (seq === generation) notice(error.message);
  } finally {
    if (seq === generation) { capturing = false; updateButton(); }
  }
}

async function save() {
  if (busy || reading || capturing || !current) return;
  if (savedId) return openMac(savedId);
  notice();
  if (!connected) {
    await connect();
    if (connected) await loadHistory();
    return;
  }
  const page = current;
  const kind = mode === 'quote' ? 'highlight' : mode === 'screen' ? 'screenshot'
    : page.messages.length ? 'conversation' : 'page';
  const fields = {
    id: (kind === 'page' && page.moment ? 'video-' : '') + crypto.randomUUID(), kind,
    source: page.source || new URL(page.url).hostname, title: page.title,
    url: page.url, note: $('note').value.trim(), tags: splitTags($('tags').value),
    text: mode === 'quote' ? page.quote.text : mode === 'screen' ? '' : page.text
  };
  if (fields.tags.length > 20 || fields.tags.some(x => x.length > 60))
    return notice('最多添加 20 个标签，每个标签不超过 60 个字符');
  if (kind === 'conversation') fields.messages = page.messages;
  if (kind === 'page' && page.article) fields.article = page.article;
  if (mode === 'screen') fields.image = screenshot;
  if (mode === 'quote') fields.anchor = page.quote.anchor;
  editField();
  busy = true;
  updateButton();
  const count = fields.article?.images.length || 0;
  let offline = count > 0 && $('offline').checked;
  let temporary = [];
  try {
    if (offline) {
      const granted = await chrome.permissions.getAll();
      const origins = imageOrigins(fields.article, page.url).filter(origin =>
        !granted.origins.includes(origin) && !granted.origins.includes('<all_urls>'));
      if (origins.length) {
        hint('仅为本次保存请求图片站点权限');
        if (await chrome.permissions.request({origins}).catch(() => false)) temporary = origins;
        else offline = false;
      }
    }
    if (count) hint(offline ? '正在保存 ' + count + ' 张图片…' : '正在保存正文和图片链接…');
    const result = await call('save', { fields, offline, temporary, tabId: page.tabId });
    savedId = result.id;
    if (count) {
      const saved = result.offline;
      hint(saved === count ? count + ' 张图已离线保存' : saved + ' 张图已离线保存，' + (count-saved) + ' 张仅保留链接');
    }
    if (view === 'archive') await loadHistory();
  } catch (error) {
    hint('');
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
  syncActions();
  $('results').textContent = (items.length === history.length ? '最近 ' : '找到 ') + items.length + ' 条';
  $('items').replaceChildren(...items.map(row));
  $('recent-list').replaceChildren(...history.slice(0, 4).map(row));
  if (!items.length) $('items').append(node('p', history.length ? '没有匹配的剪藏' : '暂时没有剪藏'));
}
async function loadHistory() {
  const seq = ++listRequest;
  // Do not leave an old search result clickable while the native list is in flight.
  history = [];
  $('items').replaceChildren();
  $('recent').hidden = true;
  $('results').textContent = '正在读取…';
  try {
    const result = connected ? await call('list') : null;
    if (seq !== listRequest) return;
    history = result?.items || [];
  } catch (error) {
    if (seq !== listRequest) return;
    notice(error.message);
  }
  renderHistory();
}
async function showItem(item) {
  const seq = ++detailRequest;
  try {
    const data = (await call('get', { id: item.id })).item;
    if (seq !== detailRequest) return;
    navigate('detail');
    $('date').textContent = date(data.updatedAt);
    $('detail-title').textContent = data.title;
    $('detail-site').textContent = data.article?.site || sourceLabel(data);
    $('detail-note').textContent = data.note;
    $('detail-note').hidden = !data.note;
    $('detail-tags').textContent = (data.tags || []).map(t => '#' + t).join('  ');
    $('body').classList.remove('clip-body');
    const info = data.article;
    const photos = info?.count ? (info.offline === info.count ? info.count + ' 张图已离线保存'
      : info.offline + ' / ' + info.count + ' 张图已离线保存') : '';
    $('detail-byline').textContent = [byline(info), photos].filter(Boolean).join(' · ');
    if (data.article) clipReader.render($('body'), data.text);
    else $('body').textContent = data.kind === 'screenshot' ? '截图保存在这台 Mac，打开 PersonOS 查看。' : data.text || data.url;
    if (data.attachmentError) notice('附件暂时不可用，已显示正文和原图链接');
    $('open-item').onclick = () => openMac(data.id);
  } catch (error) { if (seq === detailRequest) notice(error.message); }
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

$('brand').onclick = $('open').onclick = () => openMac();
$('settings').onclick = preferences;
$('log').onclick = activity;
$('history').onclick = $('all').onclick = async () => {
  $('query').value = $('filter').value = '';
  positions.archive = 0;
  navigate('archive');
  $('query').focus();
  await loadHistory();
};
$('back').onclick = () => navigate(view === 'detail' ? previous : 'home');
$('refresh').onclick = async () => {
  await read();
  if (!connecting) await connect();
  if (!current) await loadHistory();
};
for (const [button, field] of Object.entries(editors)) {
  $(button).onclick = () => editField($(field).hidden ? field : null);
}
document.addEventListener('keydown', event => {
  if (view !== 'home' || $('options').matches(':popover-open') || document.querySelector('dialog[open]')) return;
  if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !event.repeat && !event.isComposing) {
    event.preventDefault();
    $('save').click();
  }
  if (event.key === 'Escape') {
    const active = Object.keys(editors).find(key => !$(editors[key]).hidden);
    if (active) {
      event.preventDefault();
      editField();
      $(active).focus();
    }
  }
});
$('query').oninput = $('filter').onchange = renderHistory;
$('offline').onchange = $('note').oninput = $('tags').oninput = () => { if (savedId) hint(''); savedId = null; updateButton(); };
$('quote').onchange = () => chooseMode($('quote').checked ? 'quote' : 'full');
$('full').onclick = () => chooseMode('full');
$('screen').onclick = capture;
$('options').addEventListener('click', event => {
  if (event.target.closest('button')) $('options').hidePopover();
});
$('options').addEventListener('beforetoggle', () => {
  $('screen').hidden = !current || view !== 'home' || !chrome.tabs.captureVisibleTab;
  $('image-option').hidden = view !== 'home' || mode !== 'full' ||
    !current?.article?.images.some(pic => pic.url?.startsWith('https://'));
});
$('save').onclick = save;
async function refreshPage() {
  if (view !== 'home') return;
  await read();
  if (!current && !history.length) await loadHistory();
}
chrome.runtime.onMessage.addListener(msg => {
  if (msg.op === 'refresh' && msg.windowId === target.windowId) {
    navigate('home');
    if (!connecting) connect();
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
    if (!current || view === 'archive') loadHistory();
    if (view === 'home' && current?.source && mode === 'full' &&
        !$('note').value && !$('tags').value && !savedId) read();
  }
});
navigate('home');
await Promise.all([read(), connect()]);
if (!current) await loadHistory();
