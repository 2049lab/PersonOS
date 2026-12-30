import { checkSize } from './core.mjs';

const host = 'com.personos.local';

// Only the worker imports this module. The web page never gets a native bridge.
export function sendLocal(fields) {
  const request = checkSize({ v: 1, ...fields });
  return new Promise((resolve, reject) => {
    chrome.runtime.sendNativeMessage(host, request, result => {
      if (chrome.runtime.lastError)
        return reject(new Error('未连接到这台 Mac，请检查 PersonOS 浏览器连接器'));
      if (!result?.ok) {
        const error = new Error(result?.error || 'PersonOS 没有返回结果');
        error.code = result?.code;
        return reject(error);
      }
      resolve(result);
    });
  });
}

// Use one short-lived native process across all chunks, not one archive open per image.
export function readArticle(item) {
  return new Promise((resolve, reject) => {
    const port = chrome.runtime.connectNative(host);
    const chunks = [];
    let offset = 0;
    const next = () => port.postMessage({v:1, action:'articleChunk', id:item.id, version:item.version, offset});
    port.onDisconnect.addListener(() => reject(new Error(chrome.runtime.lastError?.message || '本机连接中断')));
    port.onMessage.addListener(reply => {
      if (!reply.ok || !reply.data || offset > 16_000_000) {
        reject(new Error(reply.error || '请在 Mac 上查看长文。'));
        port.disconnect();
        return;
      }
      const raw = atob(reply.data);
      offset += raw.length;
      chunks.push(Uint8Array.from(raw, c => c.charCodeAt(0)));
      if (reply.more) next();
      else {
        port.disconnect();
        resolve(new Blob(chunks).text().then(text => text.replace(/^---\n[\s\S]*?\n---\n\n/, '')));
      }
    });
    next();
  });
}
