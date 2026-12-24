// One interactive operation per process. Only the Mac host can request a read.
// Tool names and arguments come from the bundled allowlist, never from search results.
import { Client, RegistrationRejectedError, StreamableHTTPClientTransport, auth } from '@modelcontextprotocol/client'
import { createServer } from 'node:http'
import { randomBytes } from 'node:crypto'
import { once } from 'node:events'
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { directRequest } from './direct.mjs'
import { mailRequest, mailResults } from './gmail.mjs'

const gateway = new URL('https://connect.composio.dev/mcp')
const catalog = JSON.parse(readFileSync(new URL('../CloudApps/catalog.json', import.meta.url)))
const emit = value => process.stdout.write(JSON.stringify(value) + '\n')

// Never accept URLs, scopes or operation names from the process input.
function connector({ slug, hosted }) {
  const app = catalog.find(item => item.slug === slug)
  if (!app) throw Error('Unknown connector')
  if (hosted !== true || !app.direct) return app
  if (!app.hosted) throw Error('Hosted connection unavailable')
  return { slug, name: app.name, ...app.hosted }
}

function checkedURL(value, endpoint = gateway, oauthHost) {
  const trusted = new Set([endpoint.origin])
  if (oauthHost) trusted.add('https://' + oauthHost)
  const url = new URL(value)
  if (!trusted.has(url.origin) || url.username || url.password) throw Error('Unexpected OAuth host')
  return url
}

function request(endpoint, oauthHost, transport, input, init = {}) {
  const url = checkedURL(input instanceof Request ? input.url : input, endpoint, oauthHost)
  const timeout = AbortSignal.timeout(45000)
  return transport(input instanceof Request ? input : url, {
    ...init, redirect: 'error',
    signal: init.signal ? AbortSignal.any([timeout, init.signal]) : timeout,
  })
}

export async function openClient(input, saved, send = emit, fetchOverride = fetch) {
  const app = connector(input)
  const endpoint = app.direct ? new URL('https://' + app.direct + app.path) : gateway
  const scope = app.direct ? app.scope : 'openid profile email offline_access'
  const oauthHost = app.direct ? app.oauthHost : 'login.composio.dev'
  const fetchFn = request.bind(null, endpoint, oauthHost, fetchOverride)
  const credentials = saved ?? { origin: endpoint.origin }
  if (credentials.origin !== endpoint.origin) throw Error('Wrong credential scope')
  const state = randomBytes(32).toString('base64url')
  let verifier, discovery, browser
  const server = createServer()
  const callback = new Promise(resolve => {
    server.on('request', (req, res) => {
      let url
      try { url = new URL(req.url, 'http://127.0.0.1') } catch { res.writeHead(400).end(); return }
      if (req.method !== 'GET' || req.headers.host !== '127.0.0.1:' + server.address().port ||
          url.pathname !== '/callback' || url.searchParams.get('state') !== state) {
        res.writeHead(400).end()
        return
      }
      res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' })
      res.end('请返回 PersonOS 查看授权结果。')
      resolve(url.searchParams)
    })
  })
  const client = new Client({ name: 'PersonOS', version: '0.1.0' })
  try {
    // Sayver binds the consent screen's application identity to an exact loopback URI.
    // A token refresh doesn't need to occupy that port.
    if (!credentials.tokens || !app.callbackPort) {
      server.listen(app.callbackPort ?? 0, '127.0.0.1')
      await once(server, 'listening')
    }
    const redirectUrl = 'http://127.0.0.1:' + (app.callbackPort ?? server.address().port) + '/callback'
    const provider = {
      redirectUrl,
      clientMetadata: {
        client_name: 'PersonOS', redirect_uris: [redirectUrl], token_endpoint_auth_method: 'none',
        grant_types: app.codeOnly ? ['authorization_code'] : ['authorization_code', 'refresh_token'],
        response_types: ['code'],
        scope,
      },
      state: () => state,
      clientInformation: () => credentials.client,
      saveClientInformation: value => {
        if (app.slug === 'sayver' && (value.client_name !== (app.consentName ?? app.name) ||
            value.redirect_uris?.length !== 1 || value.redirect_uris[0] !== redirectUrl))
          throw Object.assign(Error('Unexpected Sayver registration'), { code: 'CALLBACK_UNREGISTERED' })
        credentials.client = value
      },
      tokens: () => credentials.tokens,
      saveTokens: value => {
        credentials.tokens = value
        send({ credentials })
      },
      codeVerifier: () => verifier,
      saveCodeVerifier: value => { verifier = value },
      discoveryState: () => discovery,
      saveDiscoveryState: value => { discovery = value },
      invalidateCredentials: scope => {
        if (scope === 'all' || scope === 'tokens') delete credentials.tokens
        if (scope === 'all' || scope === 'client') delete credentials.client
        if (scope === 'all' || scope === 'discovery') discovery = undefined
      },
      redirectToAuthorization: url => { browser = checkedURL(url, endpoint, oauthHost).href },
    }
    const transport = new StreamableHTTPClientTransport(endpoint, { authProvider: provider, fetch: fetchFn })
    if (!credentials.tokens) {
      await auth(provider, { serverUrl: endpoint, scope, fetchFn })
      if (!browser) throw Error('Missing authorization URL')
      send({ browser })
      const params = await callback
      if (params.has('error') || !params.has('code'))
        throw Object.assign(Error('Authorization declined'), { code: 'DECLINED' })
      await transport.finishAuth(params)
    }
    await client.connect(transport)
    return client
  } catch (error) {
    await client.close()
    if (app.slug === 'sayver' && error instanceof RegistrationRejectedError &&
        unpack(error.body)?.error === 'invalid_client_metadata') error.code = 'CALLBACK_UNREGISTERED'
    throw error
  } finally {
    server.close()
    server.closeAllConnections()
  }
}

function unpack(value) {
  if (typeof value !== 'string') return value
  try { return JSON.parse(value) } catch { return null }
}

async function call(client, name, args) {
  const result = await client.callTool({ name, arguments: args })
  if (result.isError) throw Error('MCP error')
  const content = result.structuredContent ?? unpack(result.content?.find(x => x.type === 'text')?.text)
  if (!content || content.successful === false || content.error) throw Error('Service error')
  return content.data ?? content
}

// Only project human-readable names. Never send raw payloads, URLs or credentials to the view.
export function titles(input, slug) {
  const names = new Set()
  const fields = ['subject', 'title', 'summary', 'displayName', 'display_name', 'full_name',
    'plural_noun', 'singular_noun', 'organizationName', 'account_name', 'business_name', 'portal_name',
    'fullName', 'first_name', 'firstName', 'workspaceName', 'channel_name', 'localizedFirstName',
    'name', 'topic', 'username', 'login', 'label', 'siteUrl', 'plain_text', 'projectName', 'fileName']
  if (slug === 'googleads') {
    const refs = unpack(input)?.resourceNames
    if (Array.isArray(refs)) return refs.filter(v => typeof v === 'string' && /^customers\/\d+$/.test(v)).slice(0, 10)
  }
  function collect(value, depth) {
    if (!value || typeof value !== 'object' || depth > 7 || names.size >= 10) return
    if (Array.isArray(value)) {
      for (const child of value.slice(0, 25)) collect(child, depth + 1)
      return
    }
    if ((slug === 'slack' || slug === 'slackbot') && (value.is_private || value.is_im || value.is_mpim)) return
    const keys = slug === 'gmail' || slug === 'outlook' ? ['subject', 'Subject']
      : slug === 'googlesuper' ? ['displayName'] : fields
    const label = keys.map(key => value[key]).find(text => typeof text === 'string' && text.trim())
    if (label && !/^https?:\/\//i.test(label)) {
      names.add(label.replace(/\s+/g, ' ').trim().slice(0, 140))
      return
    }
    for (const [key, child] of Object.entries(value)) {
      if (!/token|auth|secret|password|credential|headers|payload|attachments|metadata|permissions/i.test(key))
        collect(child, depth + 1)
    }
  }
  collect(unpack(input), 0)
  return [...names]
}

export async function run(client, input) {
  const { action, slug } = input
  const mail = action === 'gmail_search' || action === 'gmail_read'
  const source = connector(input)
  const app = mail ? { ...source, ...mailRequest(input) } : source
  if (slug !== 'sayver' && !mail && !['connect', 'check', 'preview'].includes(action)) throw Error('Invalid request')
  if (app.direct) return directRequest(client, app, input, titles)
  if (action === 'connect') {
    const result = await call(client, 'COMPOSIO_MANAGE_CONNECTIONS', { toolkits: [slug] })
    const item = result.results?.[slug] ?? result.results?.[slug.toUpperCase()]
    if (item?.redirect_url) {
      const link = checkedURL(item.redirect_url)
      if (link.origin !== gateway.origin || !link.pathname.startsWith('/link/')) throw Error('Invalid link')
      return { browser: link.href, pending: true }
    }
    if (result.summary?.active_connections === 1 && result.summary.total_toolkits === 1 && item)
      return { connected: true }
  }
  const found = await call(client, 'COMPOSIO_SEARCH_TOOLS', {
    queries: [{ use_case: app.tool ? 'Look up ' + app.tool + ' for ' + app.name : 'Check my ' + app.name + ' profile' }],
    session: { generate_id: true },
  })
  const status = found.toolkit_connection_statuses?.find(x => x.toolkit?.toLowerCase() === slug)
  if (typeof status?.has_active_connection !== 'boolean') throw Error('Connection unconfirmed')
  if (!status.has_active_connection) return { connected: false }
  if (action !== 'preview' && !mail) return { connected: true }
  if (!app.tool || !app.tool.startsWith(slug.toUpperCase() + '_')) throw Error('No approved preview')
  const batch = await call(client, 'COMPOSIO_MULTI_EXECUTE_TOOL', {
    session_id: found.session?.id, sync_response_to_workbench: false,
    tools: [{ tool_slug: app.tool, arguments: app.args }],
  })
  const row = batch.results?.[0]
  if (!row?.response || row.error || row.response.error || row.response.successful === false ||
      (row.tool_slug && row.tool_slug !== app.tool)) throw Error('Preview failed')
  const data = row.response.data ?? row.response
  if (mail) return { connected: true, messages: mailResults(data, input) }
  return { connected: true, lines: titles(data, slug) }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const parent = process.ppid
  const watchdog = setInterval(() => { if (process.ppid !== parent) process.exit(1) }, 1000)
  let client, deadline
  try {
    const input = JSON.parse(readFileSync(0, 'utf8'))
    // The Sayver QR code is valid for five minutes after the browser opens.
    const qrLogin = input.slug === 'sayver' && input.action === 'connect'
    deadline = setTimeout(() => process.exit(1), qrLogin ? 360000 : 240000)
    if (!input.credentials && input.action !== 'connect') throw Error('No login')
    client = await openClient(input, input.credentials)
    emit(await run(client, input))
  } catch (error) {
    const failure = ['CALLBACK_UNREGISTERED', 'EADDRINUSE', 'DECLINED'].includes(error.code)
      ? error.code : client ? (error.code === 'TOOL_UNAVAILABLE' ? 'tool' : 'request') : 'login'
    emit({ failure })
  } finally {
    await client?.close()
    clearTimeout(deadline)
    clearInterval(watchdog)
  }
}
