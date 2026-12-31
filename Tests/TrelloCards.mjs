import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { checkTrello, trelloCards } from '../Mac/Pico/trello-cards.mjs'

const me = { id: 'ari:cloud:trello::user/m1', username: 'test_user', email: 'ignored@example.org' }
const card = {
  id: 'ari:cloud:trello::card/workspace/w1/c1',
  name: '   Revise\n draft', url: 'https://trello.com/c/doc?private=yes#frag',
  desc: 'Only the draft', members: [me], archived: false,
  due: { date: '2026-03-11T15:00:00+08:00', complete: true },
  dateLastActivity: '2026-03-01T06:15:31.800Z', comments: [{ text: 'ignored' }],
}
const calls = []
function mock(actions = {}, extra = {}) {
  return {
    async listTools() {
      return { tools: ['trelloReadMember', 'trelloSearch', 'trelloReadCard', 'trelloWriteCard']
        .map(name => ({ name, annotations: { readOnlyHint: !name.includes('Write') } })) }
    },
    async callTool({ name, arguments: args }) {
      calls.push([name, args])
      const reply = actions[args.action]
      if (reply) return reply(args)
      if (args.action === 'get_me') return { structuredContent: { member: me } }
      throw Error('Unexpected operation')
    },
    ...extra,
  }
}
const result = data => ({ content: [{ type: 'text', text: JSON.stringify(data) }] })
const search = (...cards) => mock({ search_cards: () => result({ cards }) })
await checkTrello(mock())
assert.deepEqual(calls.splice(0), [['trelloReadMember', { action: 'get_me' }]])
await assert.rejects(checkTrello(mock({}, {
  listTools: async () => ({ tools: [{ name: 'trelloSearch', annotations: { destructiveHint: true } }] }),
})), { code: 'TOOL_UNAVAILABLE' })
assert.deepEqual(calls, [])

const rows = await trelloCards(mock({
  search_cards: ({ query, cursor }) => {
    assert.equal(query, 'member:test_user')
    if (cursor === 'next') return result({ cards: [card, { ...card, id: 'c2', members: [] }] })
    return result({ cards: [{ id: card.id }], hasMore: true, nextCursor: 'next' })
  },
  get: ({ cardIdOrUrl }) => {
    assert.equal(cardIdOrUrl, card.id)
    return { structuredContent: { card } }
  },
}))
assert.deepEqual(rows, [{
  id: 'c1', source: 'trello', account: createHash('sha256').update('trello/m1').digest('hex'),
  title: 'Revise draft', timestamp: '2026-03-01T06:15:31+00:00',
  text: 'Trello · Complete · Due 2026-03-11T07:00:00+00:00\nhttps://trello.com/c/doc\nOnly the draft',
}])
assert.equal(calls.filter(([name]) => name === 'trelloSearch').length, 2)
assert.equal(calls.filter(([name]) => name === 'trelloReadCard').length, 1)
assert.deepEqual(await trelloCards(search({ ...card, archived: true }, { ...card, id: 'c3', members: [{ id: 'm2' }] })), [])
assert.deepEqual(await trelloCards(search()), [])
assert.deepEqual(await trelloCards(search({ id: 'redacted', members: [{ id: 'm2' }] })), [])
const many = Array.from({ length: 100 }, (_, i) => ({
  ...card, id: 'k' + i, name: '🎴'.repeat(140), desc: '🧩'.repeat(4200), due: null, dueComplete: false,
}))
const entries = await trelloCards(search(...many))
assert.equal(entries.length, 100)
assert.equal([...entries[0].text.split('\n').at(-1)].length, 4097)
assert.ok(Buffer.byteLength(entries[0].title) <= 512)
assert.ok(entries[0].title.endsWith('…') && !entries[0].title.includes('�'))
await assert.rejects(trelloCards(search({ ...card, url: 'https://trello.com.example.org/c/path' })))
await assert.rejects(trelloCards(mock({
  search_cards: () => result({ cards: [{ id: 'another' }] }), get: () => result({ card }),
})))
await assert.rejects(trelloCards(mock({
  search_cards: () => result({ cards: [{ id: card.id.replace('/w1/', '/another/') }] }),
  get: () => result({ card }),
})))
await assert.rejects(trelloCards(mock({ search_cards: () => ({ isError: true }) })))
await assert.rejects(trelloCards(mock({ get_me: () => result({ ...me, username: 'foo is:archived' }) })))
await assert.rejects(trelloCards(mock({ search_cards: () => result({ cards: [], hasMore: true, nextCursor: 'repeated' }) })))
const limited = await trelloCards(mock({
  search_cards: () => result({ cards: [{ id: card.id }] }),
  get: () => result({ card: { ...card, dateLastActivity: undefined, members: Array(25).fill({ id: 'other' }) } }),
  list_by_card: () => result({ members: [me], hasMore: false }),
  list_activity: () => result({ activity: [{ date: card.dateLastActivity, commentText: 'ignored' }] }),
}))
assert.deepEqual(limited, rows)
await assert.rejects(checkTrello(mock({}, {
  listTools: async () => ({ tools: [], nextCursor: 'loop' }),
})))
console.log('PASS  Trello read-only discovery, member filtering, projection and paging')
