// Run via Tests/run.sh --cloud with the fixture catalog. No account or network is needed.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { once } from 'node:events'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const resources = resolve(process.argv[2] ?? '.build/PersonOS.app/Contents/Resources')
const { openClient, run, titles } = await import(pathToFileURL(resources + '/Pico/cloud.mjs'))
const apps = JSON.parse(readFileSync(resources + '/CloudApps/catalog.json'))
assert.equal(new Set(apps.map(x => x.slug)).size, apps.length)
assert.ok(apps.length >= 100)
const example = x => ({ structuredContent: { data: x, successful: true }, content: [] })
const direct = apps.filter(a => a.direct)
assert.equal(direct.length, 18)
assert.equal(new Set(direct.map(a => a.direct)).size, 17)
const sayver = direct.find(app => app.slug === 'sayver')
assert.equal('https://' + sayver.direct + sayver.path, 'https://sayver.example.invalid/v1/mcp')
assert.equal(sayver.scope, 'events:read todos:read')
assert.equal(sayver.callbackPort, 51892)
assert.equal(sayver.consentName, 'Codex')
const previous = apps.filter(a => a.hosted).map(a => ({ slug: a.slug, ...a.hosted, hosted: true }))
assert.equal(previous.length, 15)
for (const app of [...apps.filter(a => !a.direct), ...previous]) {
  const client = {
    async callTool({ name, arguments: args }) {
      if (name === 'COMPOSIO_MANAGE_CONNECTIONS') {
        assert.deepEqual(args, { toolkits: [app.slug] })
        return example({ results: { [app.slug]: { redirect_url: 'https://connect.composio.dev/link/test' } } })
      }
      if (name === 'COMPOSIO_SEARCH_TOOLS') return example({
        session: { id: 'id' }, toolkit_connection_statuses: [{ toolkit: app.slug, has_active_connection: true }],
      })
      assert.equal(name, 'COMPOSIO_MULTI_EXECUTE_TOOL')
      assert.equal(args.session_id, 'id')
      assert.equal(args.sync_response_to_workbench, false)
      assert.deepEqual(args.tools, [{ tool_slug: app.tool, arguments: app.args }])
      assert.doesNotMatch(app.tool, /_(?:CREATE|UPDATE|DELETE|SEND|MODIFY|ADD|WRITE|EXECUTE)_/)
      return example({ results: [{ tool_slug: app.tool, response: { data: { items: [{ subject: 'Example', displayName: 'Example' }] } } }] })
    },
  }
  assert.equal((await run(client, { slug: app.slug, hosted: app.hosted, action: 'connect' })).pending, true)
  assert.equal((await run(client, { slug: app.slug, hosted: app.hosted, action: 'check' })).connected, true)
  if (app.preview) {
    assert.ok(app.tool && app.args)
    assert.deepEqual((await run(client, { slug: app.slug, hosted: app.hosted, action: 'preview' })).lines, ['Example'])
  } else await assert.rejects(run(client, { slug: app.slug, hosted: app.hosted, action: 'preview' }))
}
const inactive = { callTool: async () => example({ toolkit_connection_statuses: [{ toolkit: 'slack', has_active_connection: false }] }) }
assert.deepEqual(await run(inactive, { slug: 'slack', action: 'preview' }), { connected: false })
await assert.rejects(run(inactive, { slug: 'gmail', action: 'preview' }))
await assert.rejects(run(inactive, { slug: 'slack', action: 'execute' }))
await assert.rejects(run({ callTool: async () => example({ results: { gmail: { redirect_url: 'https://other.example/link/123' } } }) },
  { slug: 'gmail', action: 'connect' }))
assert.deepEqual(titles({ messages: [{ subject: 'Hi', payload: { subject: 'private' } }] }, 'gmail'), ['Hi'])
assert.deepEqual(titles({ channels: [{ name: 'public' }, { name: 'private', is_private: true }] }, 'slack'), ['public'])
assert.deepEqual(titles({ connections: [{ names: [{ displayName: 'Name' }], emailAddresses: [{ value: 'x' }] }] }, 'googlesuper'), ['Name'])
assert.deepEqual(titles({ resourceNames: ['customers/123', 'unexpected'] }, 'googleads'), ['customers/123'])
console.log('PASS catalog', apps.length, 'previews', apps.filter(x => x.preview).length)

const mailId = '192fa183543e982a'
const mail = { messageId: mailId, sender: 'Demo Sender', subject: 'Meeting', messageTimestamp: '2026-12-17',
  snippet: 'Agenda', messageText: 'Hidden body', payload: { parts: [] }, access_token: 'Hidden secret' }
function gmailClient(tool, params, data) {
  return { async callTool({ name, arguments: args }) {
    if (name === 'COMPOSIO_SEARCH_TOOLS') {
      assert.ok(args.queries[0].use_case.includes(tool))
      return example({ session: { id: 'id' }, toolkit_connection_statuses: [{ toolkit: 'gmail', has_active_connection: true }] })
    }
    assert.equal(name, 'COMPOSIO_MULTI_EXECUTE_TOOL')
    assert.deepEqual(args.tools, [{ tool_slug: tool, arguments: params }])
    return example({ results: [{ tool_slug: tool, response: { data: JSON.stringify(data) } }] })
  } }
}
const search = { action: 'gmail_search', slug: 'gmail', query: 'in:inbox is:unread', limit: 3 }
const listMail = data => gmailClient('GMAIL_FETCH_EMAILS',
  { query: search.query, max_results: 3, verbose: false, include_payload: false }, data)
const results = await run(listMail({ messages: [mail] }), search)
assert.deepEqual(results.messages, [{ message_id: mailId, subject: 'Meeting', sender: 'Demo Sender',
  date: '2026-12-17', snippet: 'Agenda' }])
assert.deepEqual((await run(listMail({ messages: [] }), search)).messages, [])
await assert.rejects(run(listMail({ wrong: [] }), search))
for (const bad of [{ slug: 'slack' }, { limit: 999 }, { limit: true }, { query: '\n' }, { query: 'a'.repeat(513) }]) {
  await assert.rejects(run(inactive, { ...search, ...bad }))
}
const read = { action: 'gmail_read', slug: 'gmail', message_id: mailId }
const readMail = data => gmailClient('GMAIL_FETCH_MESSAGE_BY_MESSAGE_ID', { message_id: mailId, format: 'full' }, data)
const encoded = text => Buffer.from(text).toString('base64url')
const message = await run(readMail({ id: mailId, payload: { headers: [{ name: 'Subject', value: 'Meeting' }], parts: [
  { filename: 'hidden.txt', mimeType: 'text/plain', body: { data: encoded('Private file') } },
  { mimeType: 'multipart/alternative', parts: [{ mimeType: 'text/plain', body: { data: encoded('Discuss agenda') } }] },
] } }), read)
assert.deepEqual(message.messages, [{ message_id: mailId, subject: 'Meeting', body: 'Discuss agenda' }])
await assert.rejects(run(readMail({ ...mail, messageId: 'abcdef0123456789' }), read))
await assert.rejects(run(inactive, { ...read, message_id: 'invalid id' }))
const long = await run(readMail({ ...mail, messageText: 'x'.repeat(12000) }), read)
assert.ok(long.messages[0].body.length <= 6000 && long.messages[0].truncated === 'true')
assert.ok(!JSON.stringify(long).includes('Hidden secret'))
console.log('PASS Gmail metadata search, text projection, malformed replies, size and attachment limits')

const sites = [{ id: 'one', name: 'One' }]
const host = 'https://api.calendly.com/users/abc'
const fixtures = {
  sayver: ['list_todos', { status: 'open' }, { completion_filter: 'open', partial: false,
    todos: [{ text: 'Example', completed: false, secret: 'Hidden' }] }],
  notion: ['notion-list-pages', { source: 'recent', limit: 5 }, { results: [{ title: 'Example' }] }],
  linear: ['list_issues', { limit: 5 }, { issues: [{ title: 'Example' }] }],
  jira: ['listJiraProjects', { maxResults: 5, cloudId: 'one' }, { values: [{ name: 'Example' }] },
    'getAccessibleAtlassianResources', sites],
  confluence: ['listConfluenceSpaces', { limit: 5, cloudId: 'one' }, { results: [{ name: 'Example' }] },
    'getAccessibleAtlassianResources', sites],
  todoist: ['find-projects', { limit: 5 }, { projects: [{ name: 'Example' }] }],
  airtable: ['list_bases', {}, { bases: [{ name: 'Example' }] }],
  trello: ['trello_read_board', { action: 'list', limit: 5 }, [{ name: 'Example' }]],
  clickup: ['clickup_get_workspace_hierarchy', { max_depth: '0', limit: 5 }, { spaces: [{ name: 'Example' }] }],
  attio: ['list-objects', { limit: 5 }, { data: [{ plural_noun: 'Example' }] }],
  calendly: ['event_types-list_event_types', { count: '5', user: host }, { collection: [{ name: 'Example' }] },
    'users-get_current_user', { resource: { uri: host } }],
  contentful: ['list_spaces', { limit: 5 }, { items: [{ name: 'Example' }] }],
  gumroad: ['list_products', { limit: 5 }, { products: [{ name: 'Example' }] }],
  monday: ['list_workspaces', { limit: 5 }, { workspaces: [{ name: 'Example' }] }],
  productboard: ['entities_list_portals', {}, { portals: [{ name: 'Example' }] }],
  sentry: ['find_organizations', {}, '## Example'],
  stripe: ['list_available_accounts_or_orgs', {}, { accounts: [{ display_name: 'Example' }] }],
  typeform: ['forms-public_list_forms', { page_size: '5', account_id: 'one' }, { items: [{ title: 'Example' }] },
    'accounts-list_accounts', { accounts: sites }],
}
function fixtureClient(slug, accounts) {
  const [tool, args, response, lookup, lookupData] = fixtures[slug]
  const calls = []
  return {
    calls,
    async listTools({ cursor } = {}) {
      if (!cursor) return { tools: [{ name: 'delete_item', inputSchema: { type: 'object' } }], nextCursor: 'next' }
      assert.equal(cursor, 'next')
      if (slug === 'sayver') return { tools: ['list_todos', 'search_events', 'read_event'].map(name =>
        ({ name, inputSchema: { type: 'object' }, annotations: { readOnlyHint: true, destructiveHint: false } })) }
      return { tools: [tool, lookup].filter(Boolean).map(name => ({ name, inputSchema: { type: 'object' } })) }
    },
    async callTool({ name, arguments: params }) {
      calls.push(name)
      assert.ok(name === tool || name === lookup)
      assert.deepEqual(params, name === tool ? args : {})
      const payload = name === tool ? response : accounts ?? lookupData
      if (slug === 'sayver') return { content: [], structuredContent: payload }
      if (slug === 'airtable') return { content: [], structuredContent: payload }
      return { content: [{ type: 'text', text: typeof payload === 'string' ? payload : JSON.stringify(payload) }] }
    },
  }
}
for (const { slug } of direct) {
  const client = fixtureClient(slug)
  for (const action of ['connect', 'check']) assert.deepEqual(await run(client, { slug, action }), { connected: true })
  assert.deepEqual(client.calls, [])
  assert.deepEqual(await run(client, { slug, action: 'preview' }), { connected: true, lines: ['Example'] })
}
const multi = [...sites, { id: 'two', name: 'Two' }]
for (const slug of ['jira','confluence','typeform']) {
  const client = fixtureClient(slug, multi)
  for (const selection of [undefined, 'not-an-account']) {
    assert.deepEqual(await run(client, { slug, action: 'preview', selection }), { connected: true, options: multi })
  }
  assert.ok(client.calls.every(name => name === fixtures[slug][3]))
  assert.deepEqual((await run(client, { slug, action: 'preview', selection: 'one' })).lines, ['Example'])
}
const unexpected = { listTools: async () => ({ tools: [{ name: 'list_bases', annotations: { destructiveHint: true } }] }) }
await assert.rejects(run(unexpected, { slug: 'airtable', action: 'preview' }), { code: 'TOOL_UNAVAILABLE' })
await assert.rejects(run({ listTools: () => ({ tools: [], nextCursor: 'loop' }) }, { slug: 'jira', action: 'check' }))
await assert.rejects(run(fixtureClient('calendly', { uri: 'https://example.com/users/id' }), { slug: 'calendly', action: 'preview' }))
await assert.rejects(run(inactive, { slug: 'linear', hosted: true, action: 'preview' }))
console.log('PASS direct tool allowlists, pagination, multi-account selection and legacy previews')

const recording_id = '00000000-0000-4000-8000-000000000001'
const event_id = '00000000-0000-4000-8000-000000000002'
const hit = { recording_id, event_id, title: 'Meeting', summary: 'New agenda', local_time: '2026-12-01T12:00:00+08:00' }
const eventQuery = { start: '2026-12-01', end: '2026-12-31', query: 'agenda' }
function sayverCall(tool, args, structuredContent) {
  const client = fixtureClient('sayver')
  client.callTool = async params => {
    assert.deepEqual(params, { name: tool, arguments: args })
    return { structuredContent, content: [{ type: 'text', text: 'Hidden' }] }
  }
  return run(client, { slug: 'sayver', action: 'sayver_' + tool, ...args })
}
const found = await sayverCall('search_events', eventQuery, { events: [{ ...hit, transcript: 'Hidden' }], partial: true })
assert.deepEqual(found.sayver, { events: [hit], partial: true })
const detail = { ...hit, short_summary: '', summary_partial: true, payload: 'Hidden' }
const ids = { event_id, recording_id }
const summary = await sayverCall('read_event', ids, detail)
assert.equal(summary.sayver.summary_partial, true)
assert.ok(!('todos' in summary.sayver) && !JSON.stringify(summary).includes('Hidden'))
const related = await sayverCall('read_event', ids, { ...detail, todos_partial: true, todos: [] })
assert.deepEqual(related.sayver.todos, [])
assert.equal(related.sayver.todos_partial, true)
await assert.rejects(sayverCall('read_event', ids, { ...detail, event_id: recording_id }))
for (const status of ['open', 'completed', 'all']) {
  const row = { completed: status === 'completed', text: 'Demo', assignee: 'A', due_date: '2026-12-31' }
  const list = await sayverCall('list_todos', { status }, {
    completion_filter: status, partial: true, todos: [{ ...row, access_token: 'Hidden' }],
  })
  assert.deepEqual(list.sayver, { todos: [row], status, partial: true })
}
await assert.rejects(sayverCall('list_todos', { status: 'open' }, { partial: false }))
await assert.rejects(sayverCall('search_events', { ...eventQuery, end: '2027-01-01' }, {}))
await assert.rejects(sayverCall('search_events', { ...eventQuery, start: '2026-11-31' }, {}))
await assert.rejects(sayverCall('search_events', { ...eventQuery, query: 'x'.repeat(101) }, {}))
await assert.rejects(run(fixtureClient('sayver'), { slug: 'sayver', action: 'sayver_delete_event' }))
await assert.rejects(run(fixtureClient('sayver'), { slug: 'sayver', action: 'preview', hosted: true }))
await assert.rejects(run(fixtureClient('linear'), { slug: 'linear', action: 'sayver_list_todos', status: 'open' }))
const incomplete = { listTools: () => ({ tools: [
  { name: 'list_todos', annotations: { readOnlyHint: true } },
  { name: 'search_events', annotations: { readOnlyHint: true } },
  { name: 'read_event', annotations: { readOnlyHint: true, destructiveHint: true } },
] }) }
await assert.rejects(run(incomplete, { slug: 'sayver', action: 'check' }), { code: 'TOOL_UNAVAILABLE' })
console.log('PASS Sayver read allowlist, ranges, projections, ID matching, absent todos and truncation flags')

// Exercise the actual SDK, including discovery, dynamic registration, loopback, state and PKCE.
let origin = 'https://connect.composio.dev', directApp
const authServer = {
  issuer: origin, authorization_endpoint: origin + '/oauth/authorize',
  registration_endpoint: 'https://login.composio.dev/oauth2/register',
  token_endpoint: 'https://login.composio.dev/oauth2/token',
  grant_types_supported: ['authorization_code', 'refresh_token'], response_types_supported: ['code'],
  code_challenge_methods_supported: ['S256'], token_endpoint_auth_methods_supported: ['none'],
  scopes_supported: ['openid', 'profile', 'email', 'offline_access'],
}
let authorize, vault, redirect, callback, loginCount = 0
const reply = value => Response.json(value)
async function mockFetch(input, init) {
  const req = new Request(input, init)
  const url = new URL(req.url)
  if (url.pathname.startsWith('/.well-known/oauth-protected-resource'))
    return reply({ resource: origin + (directApp?.path ?? '/mcp'), authorization_servers: [authServer.issuer] })
  if (url.pathname === '/.well-known/oauth-authorization-server') return reply(authServer)
  if (url.pathname === '/oauth2/register') {
    const body = await req.json()
    assert.equal(body.token_endpoint_auth_method, 'none')
    assert.equal(body.scope, authServer.scopes_supported?.join(' '))
    assert.equal(body.grant_types.includes('refresh_token'), !directApp?.codeOnly)
    redirect = body.redirect_uris[0]
    if (directApp?.slug === 'sayver') {
      assert.equal(redirect, 'http://127.0.0.1:' + sayver.callbackPort + '/callback')
      assert.equal(body.client_name, 'PersonOS')
    }
    loginCount++
    return reply({ ...body, client_name: directApp?.consentName ?? body.client_name, client_id: 'public-client' })
  }
  if (url.pathname === '/oauth2/token') {
    const body = new URLSearchParams(await req.text())
    assert.equal(body.get('code'), 'testcode')
    assert.equal(body.get('redirect_uri'), redirect)
    if (directApp?.slug === 'sayver') assert.equal(body.get('resource'), origin + '/v1/mcp')
    assert.equal(createHash('sha256').update(body.get('code_verifier')).digest('base64url'), authorize.get('code_challenge'))
    return reply({ access_token: 'mock', refresh_token: 'test', token_type: 'Bearer', expires_in: 3600 })
  }
  assert.equal(url.href, origin + (directApp?.path ?? '/mcp'))
  assert.equal(req.headers.get('Authorization'), 'Bearer mock')
  if (req.method !== 'POST') return new Response(null, { status: 405 })
  const { method, id, params } = await req.json()
  if (id === undefined) return new Response(null, { status: 202 })
  if (directApp && ['tools/list', 'tools/call'].includes(method)) {
    const fixture = fixtureClient(directApp.slug)
    const result = method === 'tools/list' ? await fixture.listTools(params) : await fixture.callTool(params)
    return reply({ jsonrpc: '2.0', id, result })
  }
  const result = method === 'initialize'
    ? { protocolVersion: '2025-11-25', capabilities: { tools: {} }, serverInfo: { name: 'Mock', version: '1' } }
    : { content: [{ type: 'text', text: JSON.stringify({ successful: true, data: { results: { slack: { redirect_url: origin + '/link/test' } } } }) }] }
  return reply({ jsonrpc: '2.0', id, result })
}
function send(event) {
  if (event.credentials) vault = structuredClone(event.credentials)
  if (event.browser) {
    authorize = new URL(event.browser).searchParams
    assert.equal(authorize.get('redirect_uri'), redirect)
    assert.equal(authorize.get('code_challenge_method'), 'S256')
    callback = (async () => {
      const bad = await fetch(redirect + '?code=bad&state=invalid')
      assert.equal(bad.status, 400)
      const issuer = directApp?.slug === 'sayver' ? '&iss=' + encodeURIComponent(origin) : ''
      const good = await fetch(redirect + '?code=testcode&state=' + authorize.get('state') + issuer)
      assert.equal(good.status, 200)
    })()
  }
}
for (let i = 0; i < 2; i++) {
  const client = await openClient(apps[0], vault, send, mockFetch)
  await callback
  assert.equal((await run(client, { slug: 'slack', action: 'connect' })).pending, true)
  await client.close()
}
await assert.rejects(openClient(apps.find(app => app.slug === 'linear'), vault, send, mockFetch))
assert.equal(loginCount, 1)
assert.equal(vault.tokens.access_token, 'mock')
for (const app of direct) {
  directApp = app
  origin = 'https://' + app.direct
  const issuer = app.oauthHost ? 'https://' + app.oauthHost : origin
  Object.assign(authServer, {
    issuer, authorization_endpoint: issuer + '/authorize',
    registration_endpoint: issuer + '/oauth2/register', token_endpoint: issuer + '/oauth2/token',
    scopes_supported: app.scope?.split(' '),
    authorization_response_iss_parameter_supported: app.slug === 'sayver',
  })
  const client = await openClient(app, undefined, send, mockFetch)
  try {
    await callback
    assert.equal(vault.origin, origin)
    assert.equal(authorize.get('scope'), app.scope ?? null)
    if (app.slug === 'sayver') assert.equal(authorize.get('resource'), origin + '/v1/mcp')
    assert.deepEqual(await run(client, { slug: app.slug, action: 'preview' }), { connected: true, lines: ['Example'] })
  } finally {
    await client.close()
  }
}
console.log('PASS MCP client, OAuth discovery, registration, state, PKCE, token reuse, hosted link and direct tools')

directApp = sayver
origin = 'https://' + sayver.direct
Object.assign(authServer, {
  issuer: origin, authorization_endpoint: origin + '/authorize', registration_endpoint: origin + '/register',
  token_endpoint: origin + '/token', scopes_supported: sayver.scope.split(' '),
  authorization_response_iss_parameter_supported: true,
})
for (const rejected of [true, false]) {
  await assert.rejects(openClient(sayver, undefined, () => assert.fail('Unexpected browser'), async (input, init) => {
    const request = new Request(input, init)
    if (request.url !== origin + '/register') return mockFetch(input, init)
    if (rejected) return Response.json({ error: 'invalid_client_metadata' }, { status: 400 })
    return reply({ ...await request.json(), client_name: 'Different App', client_id: 'wrong-client' })
  }), { code: 'CALLBACK_UNREGISTERED' })
}
const occupied = createServer()
occupied.listen(sayver.callbackPort, '127.0.0.1')
await once(occupied, 'listening')
try {
  await assert.rejects(openClient(sayver, undefined, send, mockFetch), { code: 'EADDRINUSE' })
  const saved = { origin, tokens: { access_token: 'mock', token_type: 'Bearer' } }
  const client = await openClient(sayver, saved, () => assert.fail('Token reuse requested a login'), mockFetch)
  await client.close()
} finally { occupied.close() }
console.log('PASS Sayver rejects incorrect registrations and reuses credentials without a callback listener')
