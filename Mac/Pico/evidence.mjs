// Isolated preview state. Only the host supplies identities, permissions and source roles.
import { createHash } from 'node:crypto'
import { signals } from './folder-guide.mjs'

export const digest = text => createHash('sha256').update(text).digest('hex')
export const valid = (s, limit) => typeof s === 'string' && s.trim().length > 0 && s.length <= limit
const roles = ['user', 'team', 'material', 'assistant', 'unknown']
const priority = /目标|负责|改为|搁置|取消|决定|更正|复盘|定位|总结|分工|OKR|README|overview|goal|instead/i
const correction = /取消|作废|转向|改为|暂停|没有|不再|未定|更正|调整|仅供|反例|推翻|撤回|放弃|延期|取代|尚未|已完成|搁置|不对|否决|不是|暂缓|cancel|instead|withdraw|obsolete|paused|reject/i

export function terms(values) {
  if (!Array.isArray(values) || !values.length || values.length > 6 ||
      values.some(v => !valid(v, 48) || v.trim().length < 2)) throw Error('需要 1 至 6 个检索词，每个 2 至 48 字。')
  return [...new Set(values.map(v => v.trim().toLowerCase()))]
}

function normalize(r, n, seen, prior) {
  if (![r.id, r.origin, r.channel, r.title].every(v => valid(v, 512)) ||
      !valid(r.text, 65536) || !roles.includes(r.role) ||
      (r.at !== null && (!valid(r.at, 40) || !/^\d{4}-\d\d-\d\d/.test(r.at) || !Number.isFinite(Date.parse(r.at)))))
    throw Error('Invalid evidence record')
  const { id, channel, title, text, origin, role, at } = r
  const key = digest(id)
  if (seen.has(key)) throw Error('Duplicate evidence id')
  seen.add(key)
  const hash = digest(JSON.stringify([channel, title, text, origin, role, at]))
  const changed = prior.get(key) !== hash
  const tags = signals(r)
  return { n, key, hash, origin: digest(origin), title, channel, text, role, at, tags, changed,
    copy: digest(text.replace(/\s+/g, '')), body: (title + '\n' + text).toLowerCase(),
    counter: correction.test(text),
    rank: (changed ? 10 : 0) + (role === 'user' ? 3 : 0) + (priority.test(title) ? 3 : 0) +
      (priority.test(text) ? 2 : 0) + Math.min(2, tags.length) }
}

// Sample across channels first so a large course or chat archive cannot occupy the entire brief.
export function diverse(rows, size) {
  const groups = new Map(), out = [], seen = new Set(), origins = new Set()
  for (const r of rows) {
    if (!groups.has(r.channel)) groups.set(r.channel, { first: [], more: [] })
    const bucket = groups.get(r.channel)
    const list = origins.has(r.origin) ? bucket.more : bucket.first
    list.push(r)
    origins.add(r.origin)
  }
  for (let i = 0; out.length < size; i++) {
    let more = false
    for (const bucket of groups.values()) {
      const r = bucket.first[i] ?? bucket.more[i - bucket.first.length]
      if (!r) continue
      more = true
      if (!seen.has(r.copy)) out.push(r)
      seen.add(r.copy)
      if (out.length === size) break
    }
    if (!more) break
  }
  return out
}

export function prepare(snapshot, previous) {
  if (snapshot?.complete !== true || !valid(snapshot.scope, 512) || !Array.isArray(snapshot.records))
    throw Error('A complete, authorized snapshot is required')
  const scope = digest(snapshot.scope)
  const same = previous?.scope === scope && previous?.version === 1
  const prior = new Map(same ? previous.manifest : [])
  const seen = new Set()
  const rows = snapshot.records.map((r, i) => normalize(r, i + 1, seen, prior))
  const byKey = new Map(rows.map(r => [r.key, r]))
  const delta = rows.filter(r => r.changed)
  // An assistant's answer alone must not recycle its own prior conclusion as new evidence.
  const changed = delta.filter(r => r.role !== 'assistant')
  const removed = [...prior.keys()].filter(key => !seen.has(key)).length
  const findings = [], pending = [], withdrawn = []
  const affected = new Map()
  for (const f of same ? [...previous.findings, ...previous.pending] : []) {
    if (f.refs.some(ref => byKey.get(ref.key)?.hash !== ref.hash)) {
      withdrawn.push(f.key)
      continue
    }
    const matches = changed.filter(r => f.watch.some(w => r.body.includes(w)))
    if (matches.length) affected.set(f.key, new Set(matches.map(r => r.n)))
    if (matches.length || previous.pending.includes(f)) pending.push(f)
    else findings.push(f)
  }
  const state = { version: 1, scope, manifest: rows.map(r => [r.key, r.hash]), findings, pending }
  const summary = { added: delta.filter(r => !prior.has(r.key)).length,
    revised: delta.filter(r => prior.has(r.key)).length, removed, ignored: delta.length - changed.length,
    affected: affected.size, withdrawn: withdrawn.length, reset: !!previous && !same }
  return { state, rows, changed, byKey, summary, affected }
}

export function ranked(rows, words = [], challenge = false) {
  const hits = []
  for (const r of rows) {
    if (r.role === 'assistant') continue
    const matches = words.filter(w => r.body.includes(w)).length
    if (words.length && !matches) continue
    const score = r.rank + 4 * matches + (challenge && r.counter ? 30 : 0)
    hits.push({ r, score })
  }
  return hits.sort((a, b) => b.score - a.score ||
    (Date.parse(b.r.at) || 0) - (Date.parse(a.r.at) || 0) || a.r.n - b.r.n).map(h => h.r)
}
