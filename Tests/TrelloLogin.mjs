// Exercise the bundled OAuth SDK. Only the state-checked 127.0.0.1 callback uses a socket.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const resources = resolve(process.argv[2] ?? '.build/PersonOS.app/Contents/Resources')
const { runTrello } = await import(pathToFileURL(join(resources, 'Pico/trello.mjs')))
const origin = 'https://mcp.trello.com'
const auth = 'https://auth.atlassian.com'
const issuer = auth + '/fixture'
const scope = 'read:me read:account offline_access read:board:trello read:member:trello'
const metadata = {
  issuer, authorization_endpoint: auth + '/authorize', token_endpoint: auth + '/oauth/token',
  registration_endpoint: issuer + '/dcr/register', client_id_metadata_document_supported: true,
  grant_types_supported: ['authorization_code', 'refresh_token'], response_types_supported: ['code'],
  code_challenge_methods_supported: ['S256'], token_endpoint_auth_methods_supported: ['none'],
}
const member = { id: 'm1', username: 'demo' }
const card = { id: 'c1', name: 'Private title', url: 'https://trello.com/c/example', members: [member],
  archived: false, desc: '', due: null, dueComplete: false, dateLastActivity: '2026-06-01T09:00:00Z' }

async function request(input, mode = 'normal') {
  let redirect, params, callback
  const events = []
  async function transport(url, init) {
    const req = new Request(url, init)
    if (req.url === origin + '/.well-known/oauth-protected-resource/v1')
      return Response.json({ resource: origin + '/v1', authorization_servers: [issuer],
        scopes_supported: [...scope.split(' '), 'write:board:trello'] })
    if (req.url === auth + '/.well-known/oauth-authorization-server/fixture') return Response.json(metadata)
    if (req.url === metadata.registration_endpoint) {
      assert.equal(input.action, 'connect')
      const body = await req.json()
      assert.equal(body.scope, scope)
      assert.equal(body.token_endpoint_auth_method, 'none')
      redirect = body.redirect_uris[0]
      assert.match(redirect, /^http:\/\/127\.0\.0\.1:\d+\/callback$/)
      return Response.json({ ...body, client_id: 'fixture' })
    }
    if (req.url === metadata.token_endpoint) {
      const body = new URLSearchParams(await req.text())
      if (input.action === 'connect') {
        assert.equal(body.get('code'), 'demo-code')
        assert.equal(body.get('redirect_uri'), redirect)
        assert.equal(createHash('sha256').update(body.get('code_verifier')).digest('base64url'), params.get('code_challenge'))
      } else {
        assert.equal(body.get('grant_type'), 'refresh_token')
        assert.equal(body.get('refresh_token'), 'fixture-renewal')
      }
      if (mode === 'revoked') return Response.json({ error: 'invalid_grant' }, { status: 400 })
      return Response.json({ access_token: input.action === 'connect' ? 'fixture-access' : 'fixture-next',
        refresh_token: input.action === 'connect' ? 'fixture-renewal' : 'fixture-rotated', token_type: 'Bearer', scope })
    }
    assert.equal(req.url, origin + '/v1')
    if (req.method !== 'POST') return new Response(null, { status: 405 })
    if (['renew', 'revoked'].includes(mode) && req.headers.get('Authorization') === 'Bearer fixture-access')
      return new Response(null, { status: 401, headers: { 'WWW-Authenticate': 'Bearer' } })
    assert.equal(req.headers.get('Authorization'), mode === 'renew' ? 'Bearer fixture-next' : 'Bearer fixture-access')
    const { id, method, params: args } = await req.json()
    if (id === undefined) return new Response(null, { status: 202 })
    const reply = result => Response.json({ jsonrpc: '2.0', id, result })
    if (method === 'initialize') return reply({
      protocolVersion: '2025-11-25', capabilities: { tools: {} }, serverInfo: { name: 'Mock', version: '1' },
    })
    if (method === 'tools/list') return reply({ tools: mode === 'missing' ? [] :
      ['trelloSearch', 'trelloReadMember', 'trelloReadCard'].map(name => ({
        name, inputSchema: { type: 'object' }, annotations: { readOnlyHint: true },
      })) })
    if (args.name === 'trelloReadMember') return reply({ content: [], structuredContent: { member } })
    assert.equal(input.action, 'sync')
    assert.equal(args.name, 'trelloSearch')
    return reply({ content: [], structuredContent: { cards: mode === 'empty' ? [] : [card] } })
  }

  await runTrello(structuredClone(input), event => {
    events.push(structuredClone(event))
    if (event.browser) {
      params = new URL(event.browser).searchParams
      assert.equal(params.get('scope'), scope)
      assert.equal(params.get('redirect_uri'), redirect)
      assert.equal(params.get('code_challenge_method'), 'S256')
      callback = (async () => {
        assert.equal((await fetch(redirect + '?code=test&state=wrong')).status, 400)
        const result = mode === 'deny' ? 'error=access_denied' : 'code=demo-code'
        assert.equal((await fetch(redirect + '?' + result + '&state=' + params.get('state'))).status, 200)
      })()
    }
  }, transport)
  await callback
  return events
}

const connect = { action: 'connect' }
const events = await request(connect)
assert.deepEqual(events.map(event => Object.keys(event)[0]), ['browser', 'credentials', 'connected'])
assert.equal(events.at(-1).connected, true)
assert.deepEqual((await request(connect, 'deny')).slice(1), [{ failure: 'DECLINED' }])
assert.deepEqual((await request(connect, 'missing')).slice(1), [{ failure: 'tool' }])
const output = mkdtempSync(join(tmpdir(), 'trello-test-'))
try {
  const sync = { action: 'sync', output, credentials: events[1].credentials }
  assert.deepEqual(await request({ action: 'sync', output }), [{ failure: 'login' }])
  assert.deepEqual(await request(sync, 'revoked'), [{ failure: 'login' }])
  const unsafe = structuredClone(sync)
  unsafe.credentials.tokens.scope += ' write:board:trello'
  assert.deepEqual(await request(unsafe), [{ failure: 'login' }])
  assert.deepEqual(await request(sync, 'empty'), [{ connected: true }])
  assert.deepEqual(readdirSync(output), [])
  const updates = await request(sync, 'renew')
  assert.equal(updates[0].credentials.tokens.refresh_token, 'fixture-rotated')
  assert.deepEqual(updates.slice(1), [{ connected: true }])
  assert.ok(!JSON.stringify(updates).includes(card.name))
  const path = join(output, 'trello.posfeed')
  assert.equal(statSync(path).mode & 0o777, 0o600)
  assert.equal(JSON.parse(readFileSync(path, 'utf8'))[0].title, card.name)
  assert.deepEqual(await request(sync), [{ failure: 'request' }])
} finally {
  rmSync(output, { recursive: true, force: true })
}
console.log('PASS  Trello browser sign-in, consent refusal, read-only access, token rotation and private snapshots')
