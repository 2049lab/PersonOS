// One interactive authorization per process. The existing collectors only receive a user token.
import { createHash, randomBytes } from 'node:crypto'
import { once } from 'node:events'
import { readFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { pathToFileURL } from 'node:url'

const services = new Map([
  ['lichess', { origin: 'https://lichess.org', scope: 'puzzle:read', authorize: '/oauth',
    token: '/api/token', account: '/api/account', id: /^[a-zA-Z0-9_-]{1,128}$/ }],
  ['mastodon', { origin: 'https://mastodon.social', scope: 'profile', authorize: '/oauth/authorize',
    token: '/oauth/token', account: '/api/v1/accounts/verify_credentials', id: /^[1-9][0-9]{0,31}$/ }],
])

async function request(transport, url, options) {
  const reply = await transport(url, { ...options, redirect: 'error', signal: AbortSignal.timeout(30000) })
  if (!reply.ok) throw Error('Provider unavailable')
  const data = await reply.json()
  if (!data || data.error) throw Error('Invalid response')
  return data
}

// Lichess accepts public client identifiers. Mastodon binds a new client to this loopback URL.
async function register(service, redirect, transport) {
  if (service === services.get('lichess')) return { client_id: 'personos-mac' }
  const body = new URLSearchParams({ client_name: 'PersonOS', scopes: service.scope, redirect_uris: redirect })
  const { client_id, client_secret } = await request(transport, service.origin + '/api/v1/apps', { method: 'POST', body })
  if (![client_id, client_secret].every(value => typeof value === 'string' && value.length > 0 && value.length <= 1024))
    throw Error('Missing client')
  return { client_id, client_secret }
}

function waitForCode(server, state) {
  const host = '127.0.0.1:' + server.address().port
  return new Promise(resolve => {
    server.on('request', (req, res) => {
      const params = new URLSearchParams(req.url.slice('/callback'.length))
      if (req.method !== 'GET' || req.headers.host !== host || !req.url.startsWith('/callback?') ||
          params.getAll('state').length !== 1 || params.get('state') !== state) {
        res.writeHead(400).end()
        return
      }
      res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store',
        'Referrer-Policy': 'no-referrer', Connection: 'close' })
      res.end('请返回 PersonOS 查看授权结果。\nReturn to PersonOS to check your connection.')
      resolve(params)
    })
  })
}

async function authorize(service, send, transport) {
  const server = createServer({ requestTimeout: 10000, headersTimeout: 10000 })
  const state = randomBytes(32).toString('base64url')
  const verifier = randomBytes(32).toString('base64url')
  let client, redirect, params
  try {
    server.listen(0, '127.0.0.1')
    await once(server, 'listening')
    const callback = waitForCode(server, state)
    redirect = 'http://127.0.0.1:' + server.address().port + '/callback'
    client = await register(service, redirect, transport)
    const query = new URLSearchParams({
      response_type: 'code', client_id: client.client_id, redirect_uri: redirect, scope: service.scope, state,
      code_challenge_method: 'S256', code_challenge: createHash('sha256').update(verifier).digest('base64url'),
    })
    send({ browser: service.origin + service.authorize + '?' + query })
    params = await callback
  } finally {
    server.close()
    server.closeAllConnections()
  }
  if (params.get('error') === 'access_denied') return null
  if (params.has('error') || params.getAll('code').length !== 1 || !params.get('code')) throw Error('Invalid code')
  const body = new URLSearchParams({ ...client, grant_type: 'authorization_code', code: params.get('code'),
    code_verifier: verifier, redirect_uri: redirect })
  const grant = await request(transport, service.origin + service.token, { method: 'POST', body })
  // Lichess omits the optional scope field when granting the requested scope.
  if (grant.token_type?.toLowerCase() !== 'bearer' || typeof grant.access_token !== 'string' ||
      !/^[A-Za-z0-9._~+/=-]{1,4096}$/.test(grant.access_token) ||
      (grant.scope !== undefined && grant.scope !== service.scope)) throw Error('Unexpected grant')
  return grant.access_token
}

export async function browserLogin(input, send, transport = fetch) {
  let failure = 'login'
  try {
    const service = services.get(input.slug)
    if (input.action !== 'connect' || !service) throw Error('Unknown login')
    const token = await authorize(service, send, transport)
    if (!token) return send({ failure: 'DECLINED' })
    failure = 'request'
    const user = await request(transport, service.origin + service.account, {
      headers: { Authorization: 'Bearer ' + token, Accept: 'application/json' },
    })
    if (typeof user.id !== 'string' || !service.id.test(user.id)) throw Error('Invalid account')
    send({ credentials: { token } })
    send({ connected: true })
  } catch {
    send({ failure })
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const parent = process.ppid
  const watchdog = setInterval(() => { if (process.ppid !== parent) process.exit(1) }, 1000)
  const send = event => process.stdout.write(JSON.stringify(event) + '\n')
  const deadline = setTimeout(() => { send({ failure: 'login' }); process.exit(1) }, 240000)
  try {
    await browserLogin(JSON.parse(readFileSync(0, 'utf8')), send)
  } catch {
    send({ failure: 'login' })
  } finally {
    clearInterval(watchdog)
    clearTimeout(deadline)
  }
}
