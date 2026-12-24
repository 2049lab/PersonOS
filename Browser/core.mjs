// Pure helpers shared between the panel and its background service worker.
export const sites = {
  ChatGPT: ['https://chatgpt.com/*', 'https://chat.openai.com/*'],
  Claude: ['https://claude.ai/*'],
  Gemini: ['https://gemini.google.com/*']
};
export const labels = {
  page: '网页', conversation: '对话', highlight: '划线', screenshot: '截图',
  bookmark: '书签', image: '图片', note: '笔记', video: '视频此刻'
};

// The native protocol stores video moments as ordinary searchable pages.
export function displayKind(item) {
  return item.kind === 'page' && item.id?.startsWith('video-') ? 'video' : item.kind;
}

export function sourceFor(raw) {
  try {
    const url = new URL(raw);
    return Object.keys(sites).find(key => sites[key].includes(url.origin + '/*')) || '';
  } catch { return ''; }
}

export function safeURL(raw) {
  const url = new URL(raw);
  if (!['https:', 'http:'].includes(url.protocol) || url.username || url.password)
    throw new Error('仅支持普通网页');
  // Avoid retaining URL fragments, tracking parameters and sign-in secrets.
  url.hash = '';
  for (const key of [...url.searchParams.keys()]) {
    if (!/^(id|p|v|page|article|story|post|item|doc|index|lang)$/i.test(key))
      url.searchParams.delete(key);
  }
  return url.href;
}

export function isThread(raw) {
  const source = sourceFor(raw);
  if (!source) return false;
  const { pathname, searchParams } = new URL(raw);
  if (searchParams.get('temporary-chat') === 'true') return false;
  const path = pathname.replace(/^\/u\/\d+/, '');
  return ({
    ChatGPT: /^\/(?:g\/[^/]+\/)?c\/[a-z0-9_-]+\/?$/i,
    Claude: /^\/chat\/[a-z0-9_-]+\/?$/i,
    Gemini: /^\/app\/[a-z0-9_-]+\/?$/i
  })[source].test(path);
}

// Preserve DOM boundaries, including quoted speaker labels inside a message.
export function dialogueRequest({ messages, text, ...fields }) {
  const { url, source } = fields;
  if (fields.kind !== 'conversation' || !isThread(url) || sourceFor(url) !== source ||
      !Array.isArray(messages) || !messages.length ||
      messages.some(m => !['我', source].includes(m.role) || typeof m.text !== 'string' || !m.text.trim()) ||
      messages.map(m => m.role + '\n' + m.text).join('\n\n') !== text)
    throw new Error('无法确认对话内容，请刷新预览');
  const turns = messages.map(m => ({role: m.role === '我' ? 'user' : 'assistant', text: m.text}));
  return { ...fields, action: 'saveDialogue', turns };
}

export function splitTags(input) {
  return [...new Set(input.split(/[，,\s]+/u).map(x => x.replace(/^#+/, '')).filter(Boolean))];
}

export async function digest(text) {
  const bytes = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return Array.from(new Uint8Array(bytes), x => x.toString(16).padStart(2, '0')).join('');
}

export function checkSize(payload) {
  if (new TextEncoder().encode(JSON.stringify(payload)).byteLength > 11_900_000)
    throw new Error('内容超过 12 MB，请选取部分文字或缩小截图范围');
  return payload;
}

export function filterHistory(items, query, filter) {
  const q = query.trim().toLowerCase();
  return items.filter(item =>
    (!filter || item.source === filter || displayKind(item) === filter) &&
    [item.title, item.source, item.text, item.note, item.url, ...(item.tags || [])]
      .some(x => String(x || '').toLowerCase().includes(q)));
}

// The connector's v1 get response keeps at most 780,000 UTF-8 bytes. Treat a
// value at that boundary as incomplete, even if it happens to end in a word.
const readLimit = 780_000;
export function autoDecision(page, prior) {
  const { generating, messages, source, text, url } = page;
  if (generating || !text || messages.length < 2 || messages[0].role !== '我' ||
      messages.at(-1).role !== source || messages.some(row => !row.text.trim())) return 'wait';
  if (prior === undefined) return 'save';
  if (!prior || prior.url !== url || prior.kind !== 'conversation' || !prior.text ||
      new TextEncoder().encode(prior.text).length >= readLimit) return 'protected';
  if (prior.text === text) return 'same';

  // The old transcript must be present verbatim. Match whole messages, never
  // speaker-like strings embedded in code blocks or in a model's free text.
  const starts = new Set(), ends = new Set();
  let offset = 0;
  for (const row of messages) {
    if (row.role === '我') starts.add(offset);
    offset += row.role.length + 1 + row.text.length;
    if (row.role === source) ends.add(offset);
    offset += 2;
  }
  for (let at = text.indexOf(prior.text); at >= 0; at = text.indexOf(prior.text, at + 1)) {
    if (starts.has(at) && ends.has(at + prior.text.length)) return 'save';
  }
  return 'protected';
}
