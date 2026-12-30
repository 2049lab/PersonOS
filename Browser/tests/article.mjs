// Run with the same isolated Chromium and Playwright Core as browser.mjs.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
const { chromium } = createRequire(import.meta.url)(process.env.PLAYWRIGHT_CORE || 'playwright-core');
const browser = await chromium.launch({ executablePath: process.env.CHROME_TEST_BIN });
const inline = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
try {
  const page = await browser.newPage();
  const url = 'https://sample.invalid/research/part-2';
  const requests = [];
  await page.route('**/*', route => {
    requests.push(route.request().url());
    return route.request().url() === url ? route.fulfill({contentType:'text/html', body: `
      <!doctype html><title>Lanterns | Field Notes</title>
      <meta property="og:title" content="Lanterns"><meta name="author" content="Sam">
      <meta name="description" content="&lt;p&gt;A light in the dark&lt;/p&gt;">
      <meta property="article:published_time" content="2025-06-12T10:45:00Z">
      <nav>NO NAV</nav><main><article><h1>Lanterns</h1><h2>First section</h2>
      <p>A small <b>experiment</b> with <a href="../work?id=5&token=private">notes</a>.</p>
      <figure><img data-src="/full.png?token=private" alt="The chart"><figcaption>Brightness</figcaption></figure>
      <p><img src="${inline}"></p><p><img src="/full.png" alt="Again"></p>
      <h3>Details</h3><pre><code class="language-python">if x &lt; 4:\n    print("ok")\n</code></pre>
      <blockquote>Quoted</blockquote><ul><li>One</li><li>Two</li></ul>
      <table><tr><th>Name</th><th>Value</th></tr><tr><td>A</td><td>42</td></tr></table>
      <p hidden>NO HIDDEN</p><div style="display:none">NO CSS</div>
      <input value="NO FIELD"><div contenteditable>NO DRAFT</div>
      <a href="javascript:alert(1)">unsafe</a><img src="file:///private/hidden.png">
      <img src="data:image/svg+xml;base64,PHN2Zy8+"></article><aside>NO ASIDE</aside></main>`}) : route.abort();
  });
  await page.goto(url);
  requests.length = 0;
  const inject = async file => page.addScriptTag({path:fileURLToPath(new URL('../'+file,import.meta.url))});
  await inject('extract.js');
  const read = () => page.evaluate(() => globalThis.personOSRead({thread:false}));
  await inject('vendor/defuddle.js');
  await inject('article.js');
  const {article, text} = await read();
  assert.equal(article?.images.length, 3);
  assert.equal(article.images[0].url, 'https://sample.invalid/full.png');
  assert.equal(article.images[1].data, inline);
  assert.equal(article.images[2].url, article.images[0].url);
  assert.equal(article.author, 'Sam');
  assert.match(article.published,/^2025-06-12/);
  assert.equal(article.description,'A light in the dark');
  assert.doesNotMatch(text, /NO |private|base64|javascript:|file:|Lanterns/);
  for (const piece of ['## First section', '### Details', '**experiment**', 'https://sample.invalid/work?id=5',
    'Brightness', '\x60\x60\x60', '    print("ok")', '> Quoted', 'One', '|']) assert.ok(text.includes(piece), text);
  assert.ok(text.indexOf('[pos-1]') < text.indexOf('Brightness'));
  assert.ok(text.indexOf('Brightness') < text.indexOf('[pos-2]'));
  assert.deepEqual(requests, [], 'parsing must not issue requests');
  console.log('PASS article metadata, media order, Markdown blocks and privacy');
} finally { await browser.close(); }
