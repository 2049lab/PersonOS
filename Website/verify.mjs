// Catch GitHub Pages subpath errors, missing translations and broken section links in the built site.
import { strict as assert } from 'node:assert'
import { existsSync, globSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'
import { parse } from 'parse5'
import { groups } from './src/data/collectors.mjs'
import catalog from './src/data/catalog.json' with { type: 'json' }
import english from './src/data/english.json' with { type: 'json' }
import { sidebar } from './src/navigation.mjs'

const root = new URL('https://2049lab.github.io/PersonOS/')
const pages = new Map()
const files = globSync('dist/**/*.html')
function* elements(node) {
  if (node.tagName) yield node
  for (const child of node.childNodes ?? []) yield* elements(child)
}
const order = sidebar.flatMap(group => group.items.map(slug => slug === 'index' ? '' : slug + '/'))

function checkNavigation(doc, path) {
  const [locale, ...rest] = path.split('/')
  const alternate = locale === 'zh' ? 'en' : 'zh'
  const nodes = [...elements(doc)]
  const tree = nodes.find(node => node.tagName === 'sl-sidebar-state-persist')
  assert.ok(tree, path + ' missing sidebar')
  const anchors = [...elements(tree)].filter(node => node.tagName === 'a')
  const attr = (node, key) => node.attrs.find(a => a.name === key)?.value
  assert.deepEqual(anchors.map(a => attr(a, 'href')), order.map(slug => root.pathname + locale + '/' + slug), path)
  assert.deepEqual(anchors.filter(a => attr(a, 'aria-current') === 'page').map(a => attr(a, 'href')), [root.pathname + path])
  const translation = root.pathname + alternate + '/' + rest.join('/')
  for (const area of ['header', 'sl-sidebar-pane']) {
    const controls = [...elements(nodes.find(node => node.tagName === area))]
    assert.ok(!controls.some(node => node.tagName === 'select' || node.tagName === 'nav'), path + ' repeated menu')
    assert.ok(controls.some(node => node.tagName === 'a' && attr(node, 'href') === translation), path + ' translation')
  }
}

for (const file of files) {
  const path = relative('dist', file).replaceAll('\\', '/').replace(/index\.html$/, '')
  const ids = new Set()
  const links = []
  const doc = parse(readFileSync(file, 'utf8'))
  for (const node of elements(doc)) {
    const attrs = Object.fromEntries(node.attrs.map(attr => [attr.name, attr.value]))
    if (attrs.id) ids.add(attrs.id)
    if (attrs.href) links.push(attrs.href)
    if (attrs.src) links.push(attrs.src)
    if (node.tagName === 'img' && attrs.src) assert.ok('alt' in attrs, file + ' missing alt')
  }
  if (/^(zh|en)\//.test(path) && !path.endsWith('/guide/shortcuts/')) checkNavigation(doc, path)
  pages.set(path, { ids, links })
}

for (const [path, page] of pages) {
  for (const link of page.links) {
    const url = new URL(link, new URL(path, root))
    if (url.origin !== root.origin) continue
    const message = path + ' → ' + link
    assert.ok(url.pathname.startsWith(root.pathname), message)
    const target = decodeURIComponent(url.pathname.slice(root.pathname.length))
    if (pages.has(target)) {
      if (url.hash) assert.ok(pages.get(target).ids.has(decodeURIComponent(url.hash.slice(1))), message)
    } else {
      assert.ok(target && existsSync(join('dist', target)) && !target.endsWith('/'), message)
    }
  }
}

const { languages } = JSON.parse(readFileSync('dist/pagefind/pagefind-entry.json', 'utf8'))
const topics = lang => [...pages.keys()].filter(p => p.startsWith(lang + '/') && !p.endsWith('/guide/shortcuts/')).map(p => p.slice(3)).sort()
const zh = topics('zh')
assert.ok(pages.has('') && zh.includes('') && zh.includes('develop/architecture/'))
assert.deepEqual(zh, topics('en'))
assert.deepEqual(zh, order.toSorted())
const ids = Object.keys(catalog.entries).sort()
assert.deepEqual(Object.values(groups).flat().sort(), ids)
assert.deepEqual(Object.keys(english).sort(), ids)
for (const id of ids) {
  assert.ok(english[id].length === 2 && english[id].every(value => value.trim()), id)
  for (const lang of ['zh', 'en']) {
    const page = pages.get(lang + '/connect/catalog/')
    assert.ok(page.ids.has(id), id)
    assert.ok(page.links.includes('https://github.com/2049lab/personos-hub/tree/main/connectors/' + id), id)
  }
}
console.log('Checked ' + ids.length + ' collector descriptions, groups and Hub links per language.')
assert.equal(languages.en.page_count, zh.length)
assert.equal(languages['zh-cn'].page_count, zh.length)
console.log('Checked navigation, translations, links, fragments, assets and search for ' + zh.length + ' topics in two languages.')
