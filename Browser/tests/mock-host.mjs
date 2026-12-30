import { checkSize } from './core.mjs';

const saved = new Map();
export async function sendLocal(message) {
  checkSize(message);
  switch (message.action) {
    case 'ping': return { ok: true, enabled: true, version: '1' };
    case 'list': return { ok: true, items: [...saved.values()].reverse() };
    case 'get':
      if (!saved.has(message.id)) throw new Error('没有找到这条剪藏');
      return { ok: true, item: saved.get(message.id) };
    case 'saveDialogue':
      return sendLocal({ ...message, action: 'save', text: message.turns.map(t =>
        (t.role === 'user' ? '我' : message.source) + '\n' + t.text).join('\n\n') });
    case 'saveArticle':
      return sendLocal({...message, action:'save', text: message.text + (message.article.images.length ? '\n\n' : '') +
        message.article.images.map((image,i) => `[pos-${i+1}]: ${image.data || image.url}`).join('\n')});
    case 'save':
      if (saved.has(message.id) && saved.get(message.id).url !== message.url)
        throw new Error('记录标识冲突');
      saved.set(message.id, { ...message, updatedAt: Date.now() });
      return { ok: true, id: message.id, offline: message.article?.images.filter(pic => pic.data).length };
    case 'open': return { ok: true };
    default: throw new Error('未知操作');
  }
}

export async function readArticle(item) { return item.text; }
