// Node 24 can load our dependency-free TypeScript labels directly.
import assert from 'node:assert/strict'
globalThis.document = { documentElement: {}, title: '' }
const sample = 'Example 中文 & <example>'
for (const language of ['en', 'zh-Hans']) {
  globalThis.window = { personOSLanguage: language }
  const { ui } = await import('../Mac/Chat/language.ts?' + language)
  assert.equal(document.documentElement.lang, language)
  assert.equal(document.title, language === 'en' ? 'Transcript' : '会话原文')
  assert.ok(ui.current(sample).endsWith(sample))
  assert.ok(ui.transcript(sample).startsWith(sample))
  assert.ok(ui.unavailable(2).includes('2'))
  for (const [key, value] of Object.entries(ui)) {
    if (key === 'locale') continue
    const label = typeof value === 'function' ? value(1) : value
    assert.ok(label.length > 0)
    assert.equal(/\p{Script=Han}/u.test(label), language !== 'en', key)
  }
  console.log('OK transcript', language, Object.keys(ui).length - 1, 'labels')
}
