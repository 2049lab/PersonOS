// Use the authorized workspace only. Never turn a server-supplied name or URL into a new operation.
import { createHash } from 'node:crypto'

const allowed = {
  trelloReadMember: ['trelloReadMember', 'trello_read_member'],
  trelloSearch: ['trelloSearch', 'trello_search'],
  trelloReadCard: ['trelloReadCard', 'trello_read_card'],
}
function requireValue(ok) {
  if (!ok) throw Error('Unexpected Trello response')
}

async function reader(client) {
  const tools = new Map(), seen = new Set()
  let cursor
  do {
    requireValue(!seen.has(cursor) && seen.size < 10)
    seen.add(cursor)
    const page = await client.listTools(cursor ? { cursor } : {})
    for (const tool of page.tools) {
      if (tool.annotations?.destructiveHint || tool.annotations?.readOnlyHint === false) continue
      for (const [key, names] of Object.entries(allowed)) {
        if (names.includes(tool.name)) tools.set(key, tool)
      }
    }
    cursor = page.nextCursor
  } while (cursor && tools.size < 3)
  if (tools.size !== 3) throw Object.assign(Error('Missing Trello tools'), { code: 'TOOL_UNAVAILABLE' })

  async function call(name, args) {
    const tool = tools.get(name)
    const actions = tool.inputSchema?.properties?.action?.enum
    if (actions && !actions.includes(args.action)) {
      throw Object.assign(Error('Unavailable Trello action'), { code: 'TOOL_UNAVAILABLE' })
    }
    const reply = await client.callTool({ name: tool.name, arguments: args })
    requireValue(!reply.isError)
    const data = reply.structuredContent ?? JSON.parse(reply.content?.find(part => part.type === 'text')?.text)
    requireValue(data && !data.error && !data.errors && data.successful !== false)
    return data.data ?? data.result ?? data
  }

  const profile = await call('trelloReadMember', { action: 'get_me' })
  const { id, username } = profile.member ?? profile.me ?? profile
  requireValue(typeof username === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(username))
  return { call, owner: memberID(id), username }
}

export async function checkTrello(client) {
  await reader(client)
}

function memberID(id) {
  requireValue(typeof id === 'string' && /^(ari:cloud:trello::user\/)?[a-zA-Z0-9_-]{1,128}$/.test(id))
  return id.split('/').at(-1)
}
function cardID(id) {
  requireValue(typeof id === 'string' && /^(ari:cloud:trello::card\/workspace\/[a-zA-Z0-9_-]+\/)?[a-zA-Z0-9_-]{1,128}$/.test(id))
  return id.split('/').at(-1)
}

function timestamp(value) {
  requireValue(typeof value === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)$/.test(value))
  return new Date(value).toISOString().slice(0, 19) + '+00:00'
}

function title(value) {
  requireValue(typeof value === 'string')
  const text = value.trim().replace(/\s+/gu, ' ').replace(/\p{C}/gu, '').trim()
  requireValue(text)
  if (Buffer.byteLength(text) <= 512) return text
  let end = 509
  const bytes = Buffer.from(text)
  while ((bytes[end] & 0xc0) === 0x80) end--
  return bytes.toString('utf8', 0, end) + '…'
}

function link(card) {
  let url = card.shortUrl ?? card.url
  if (!url) {
    requireValue(typeof card.shortLink === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(card.shortLink))
    url = 'https://trello.com/c/' + card.shortLink
  }
  requireValue(typeof url === 'string' && url.length < 2048 && /^https:\/\/trello\.com\/c\/[a-zA-Z0-9_-]+([/?#]|$)/.test(url))
  const parsed = new URL(url)
  requireValue(parsed.pathname.startsWith('/c/'))
  return parsed.origin + parsed.pathname
}

function updated(card) {
  return card.dateLastActivity ?? card.lastActivityAt ?? card.lastActivityDate ?? card.updatedAt
}

async function assigned({ call, owner }, card) {
  let members = card.members ?? card.idMembers
  requireValue(Array.isArray(members))
  const includesOwner = people => people.some(m => memberID(m.id ?? m) === owner)
  if (includesOwner(members)) return true
  if (members.length < 25 && !card.membersHasMore) return false

  // Trello truncates the embedded preview at 25 members.
  let cursor
  const seen = new Set()
  do {
    requireValue(!seen.has(cursor) && seen.size < 10)
    seen.add(cursor)
    const page = await call('trelloReadMember', {
      action: 'list_by_card', cardId: card.id, limit: 100, ...(cursor ? { cursor } : {}),
    })
    members = page.members
    requireValue(Array.isArray(members))
    if (includesOwner(members)) return true
    cursor = page.hasMore && page.nextCursor
    if (page.hasMore) requireValue(typeof cursor === 'string' && cursor.length > 0)
  } while (cursor)
  return false
}

function archived(card) {
  return card.closed || card.archived || card.isArchived
}

async function project(source, hit, account) {
  if (archived(hit)) return
  let card = hit
  const read = args => source.call('trelloReadCard', { cardIdOrUrl: hit.id, ...args })
  if (!(hit.members ?? hit.idMembers) || !updated(hit) || !hit.name || !(hit.url ?? hit.shortUrl ?? hit.shortLink)
      || !('description' in hit || 'desc' in hit) || !('due' in hit || 'dueDate' in hit)) {
    const preview = hit.members ?? hit.idMembers
    if (preview && preview.length < 25 && !hit.membersHasMore && !await assigned(source, hit)) return
    const reply = await read({ action: 'get' })
    card = reply.card ?? reply
    requireValue(cardID(card.id) === cardID(hit.id))
    if (hit.id.startsWith('ari:') && card.id.startsWith('ari:')) requireValue(card.id === hit.id)
    if (archived(card)) return
  }
  if (!await assigned(source, card)) return
  let date = updated(card)
  if (!date) {
    const page = await read({ action: 'list_activity', limit: 1 })
    date = page.activity?.[0]?.date
  }
  const due = card.due?.date ?? card.dueDate ?? (typeof card.due === 'string' ? card.due : null)
  const done = card.dueComplete ?? card.due?.complete ?? card.due?.isComplete
    ?? card.isComplete ?? card.complete ?? card.isDone
  requireValue(done == null || typeof done === 'boolean')
  let status = 'Trello · ' + (done ? 'Complete' : 'Open')
  if (due) status += ' · Due ' + timestamp(due)
  const parts = [status, link(card)]
  const desc = card.desc ?? card.description ?? ''
  requireValue(typeof desc === 'string' && !desc.includes('\0'))
  const chars = [...desc.trim()]
  if (chars.length) parts.push(chars.slice(0, 4096).join('') + (chars.length > 4096 ? '…' : ''))
  return {
    source: 'trello', account, id: cardID(card.id), title: title(card.name),
    timestamp: timestamp(date), text: parts.join('\n'),
  }
}

export async function trelloCards(client) {
  const source = await reader(client)
  // Keep record identity stable for users migrating from the REST collector.
  const account = createHash('sha256').update('trello/' + source.owner).digest('hex')
  const hits = new Map(), cursors = new Set()
  let cursor
  do {
    requireValue(!cursors.has(cursor) && cursors.size < 10)
    cursors.add(cursor)
    const page = await source.call('trelloSearch', {
      action: 'search_cards', query: 'member:' + source.username, limit: 100 - hits.size,
      ...(cursor ? { cursor } : {}),
    })
    const cards = page.cards ?? page.results ?? page
    requireValue(Array.isArray(cards) && cards.length <= 100)
    for (const result of cards) {
      const hit = result.card ?? result
      const id = cardID(hit.id)
      if (!hits.has(id)) hits.set(id, hit)
      if (hits.size === 100) break
    }
    const more = page.pageInfo?.hasNextPage ?? page.hasMore ?? page.hasNextPage
    cursor = more === false ? null : page.nextCursor ?? (more && page.pageInfo?.endCursor)
    if (more || cursor) requireValue(typeof cursor === 'string' && cursor.length > 0)
  } while (cursor && hits.size < 100)

  const rows = [], cards = [...hits.values()]
  for (let offset = 0; offset < cards.length; offset += 4) {
    const batch = cards.slice(offset, offset + 4)
    rows.push(...await Promise.all(batch.map(card => project(source, card, account))))
  }
  return rows.filter(Boolean).sort((a, b) => b.timestamp.localeCompare(a.timestamp))
}
