// Refresh the checked-in public catalog without running Hub code in the site build.
import { strict as assert } from 'node:assert'
import { writeFileSync } from 'node:fs'
import english from './src/data/english.json' with { type: 'json' }

const revision = process.argv[2]
assert.match(revision ?? '', /^[a-f0-9]{40}$/, 'Pass the full public Hub commit SHA.')
const url = 'https://raw.githubusercontent.com/2049lab/personos-hub/' + revision + '/index.json'
const response = await fetch(url, { signal: AbortSignal.timeout(20000) })
assert.ok(response.ok, response.statusText)
const { connectors, scoped, disclosures } = await response.json()
const entries = [...connectors, ...scoped].sort((a, b) => a.id < b.id ? -1 : 1)
const rows = {}
for (const { id, kind, name, sources, manifest } of entries) {
  assert.match(id, /^[a-z0-9-]+$/)
  assert.equal(kind, 'collector')
  assert.equal(manifest, 'connectors/' + id + '/connector.json')
  assert.ok(!Object.hasOwn(rows, id), id)
  const { reads, saves } = disclosures[id]
  assert.ok([name, reads, saves, ...sources].every(text => typeof text === 'string' && text.trim()), id)
  rows[id] = { name, reads, saves, aliases: sources.filter(source => source !== id) }
}
assert.deepEqual(Object.keys(rows), Object.keys(english).sort(), 'Update the English entries to match Hub.')
const lines = Object.entries(rows).map(([id, data]) => '    "' + id + '": ' + JSON.stringify(data))
writeFileSync('src/data/catalog.json', '{\n  "revision": "' + revision + '",\n  "entries": {\n' + lines.join(',\n') + '\n  }\n}\n')
console.log('Imported ' + entries.length + ' collectors. Review the English copy for changed entries.')
