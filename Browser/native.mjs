import { checkSize } from './core.mjs';

// Only the worker imports this module. The web page never gets a native bridge.
export function sendLocal(fields) {
  const request = checkSize({ v: 1, ...fields });
  return new Promise((resolve, reject) => {
    chrome.runtime.sendNativeMessage('com.personos.local', request, result => {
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
