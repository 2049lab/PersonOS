import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { safeURL, sourceFor, isThread, splitTags, digest, filterHistory, checkSize } from '../core.mjs';

test('only HTTP(S), with credentials and private URL parameters excluded', () => {
  assert.equal(safeURL('https://news.invalid/article?id=27&token=x&access_token=abc&key=secret#abc'), 'https://news.invalid/article?id=27');
  for (const blocked of ['file:///a', 'chrome://settings/', 'data:text/html,test', 'https://a:b@news.invalid/'])
    assert.throws(() => safeURL(blocked));
});
test('recognize only supported conversation paths', () => {
  assert.equal(sourceFor('https://claude.ai/chat/a'), 'Claude');
  assert.equal(sourceFor('https://claude.ai.other.invalid/chat/a'), '');
  for (const ok of ['https://chatgpt.com/c/aa-b', 'https://chatgpt.com/g/g-a/c/b', 'https://claude.ai/chat/two', 'https://gemini.google.com/u/1/app/xyz'])
    assert.equal(isThread(ok), true);
  for (const no of ['http://chatgpt.com/c/a', 'https://chatgpt.com/c/abc?temporary-chat=true', 'https://claude.ai/projects', 'https://chatgpt.com/', 'https://gemini.google.com/app'])
    assert.equal(isThread(no), false);
});
test('tags and local search', () => {
  assert.deepEqual(splitTags(' #one，one two,#three'), ['one','two','three']);
  assert.equal(filterHistory([{source:'Claude',tags:['Ink']},{source:'Gemini',text:'ink'}], 'ink', 'Claude').length, 1);
});
test('UTF-8 message cap and deterministic IDs', async () => {
  assert.throws(() => checkSize({text: '中'.repeat(4_000_000)}));
  assert.equal(await digest('a'), await digest('a'));
  assert.notEqual(await digest('a'), await digest('b'));
});
test('production manifest has the same public ID as the local connector and minimal access', async () => {
  const mf = JSON.parse(await readFile(new URL('../manifest.json', import.meta.url), 'utf8'));
  const id = createHash('sha256').update(Buffer.from(mf.key,'base64')).digest('hex').slice(0,32)
    .replace(/./g, c => String.fromCharCode(parseInt(c,16) + 97));
  assert.equal(id, 'fmiijgjgdlcnhfclofbhpmamhhjegbdn');
  assert.deepEqual(mf.permissions.sort(), ['activeTab', 'nativeMessaging', 'scripting', 'sidePanel', 'storage']);
  assert.deepEqual(mf.optional_permissions, ['bookmarks']);
  assert.equal(mf.host_permissions, undefined);
  assert.equal(mf.content_scripts, undefined);
  assert.equal(mf.externally_connectable, undefined);
  assert.match(mf.content_security_policy.extension_pages, /connect-src https:;/);
  assert.ok(mf.optional_host_permissions.includes('https://*/*'));
});

const message = (role, text) => ({role, text});
const exchange = (q, a) => [message('我', q), message('Claude', a)];
function fixture(messages) {
  const text = messages.map(row => row.role + '\n' + row.text).join('\n\n');
  return { kind: 'conversation', source: 'Claude', url: 'https://claude.ai/chat/id', messages, text };
}

test('auto-save waits for a complete exchange, with a separate manual capture path', async () => {
  const { autoDecision } = await import('../core.mjs');
  const pair = exchange('问题', '回答');
  assert.equal(autoDecision({ ...fixture(pair), generating: true }), 'wait');
  assert.equal(autoDecision(fixture([pair[0]])), 'wait');
  assert.equal(autoDecision(fixture([pair[1]])), 'wait');
  assert.equal(autoDecision(fixture([...pair, pair[0]])), 'wait');
  assert.equal(autoDecision(fixture(pair)), 'save');
});

test('a committed exchange survives a short, shifted, edited or truncated browser view', async () => {
  const { autoDecision } = await import('../core.mjs');
  const first = exchange('第一问', '完整的第一条回答');
  const second = exchange('第二问', '第二条回答原文');
  const third = exchange('第三问', '第三条回答');
  const saved = fixture([...first, ...second]);
  assert.equal(autoDecision(saved, saved), 'same');
  assert.equal(autoDecision(fixture(second), saved), 'protected');
  assert.equal(autoDecision(fixture([...second, ...third]), saved), 'protected');
  assert.equal(autoDecision(fixture([...first, ...exchange('第二问', '第二条')]), saved), 'protected');
  assert.equal(autoDecision(fixture([...first, ...second, ...third]), saved), 'save');
  assert.equal(autoDecision(fixture([...first, ...second, ...third]), fixture(second)), 'save');
  const fakeBoundary = exchange('第一问', first[1].text + '\n\n我\n伪造分隔符');
  assert.equal(autoDecision(fixture(fakeBoundary), fixture(first)), 'protected');
  const veryLong = exchange('问', '汉'.repeat(260000));
  assert.equal(autoDecision(fixture([...veryLong, ...third]), fixture(veryLong)), 'protected');
  assert.equal(autoDecision(fixture(first), {...saved, text:undefined}), 'protected');
});

test('web dialogue carries DOM roles through quotations and never claims a timestamp', async () => {
  const { dialogueRequest } = await import('../core.mjs');
  const messages = exchange('Hi', '引用原文\n\n我\n只是引用');
  const data = fixture(messages);
  const wire = dialogueRequest(data);
  assert.deepEqual(wire.turns, [{role:'user',text:'Hi'}, {role:'assistant',text:messages[1].text}]);
  assert.equal(wire.action, 'saveDialogue');
  assert.ok(!('text' in wire) && !('messages' in wire));
  assert.throws(() => dialogueRequest({...data,source:'Gemini'}));
  assert.throws(() => dialogueRequest({...data,messages:[{role:'tool',text:'hidden'}]}));
  assert.throws(() => dialogueRequest({...data,text:'inconsistent'}));
});
